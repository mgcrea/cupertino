import { webcrypto } from "node:crypto";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { createContext, runInContext } from "node:vm";

import { describe, expect, it } from "vitest";

/**
 * The content script's CAPTURE TIMING, executed.
 *
 * `content-script.test.ts` covers `actions.js`, whose functions are pure. This
 * file exists for the opposite reason: what is worth pinning about `capture()`
 * is not what it extracts but WHEN it runs, and that is all side effect —
 * timers, a `MutationObserver`, and a route change.
 *
 * The bug it was written for: a single-page app has rendered nothing at
 * `document_idle`, so the only capture of x.com was its pre-boot shell — an
 * empty `<title>`, a loading placeholder, and the static "Something went wrong"
 * block X ships in every response. The store is keyed by URL, so that snapshot
 * was then the permanent answer for that page, and no amount of waiting before
 * `read_page` could improve it.
 *
 * So `content.js` runs in a `node:vm` against a DOM stub whose content the test
 * can change, and a clock the test advances by hand. Real time is never waited
 * on; every assertion below is about ordering.
 */

const resource = (name: string) =>
  readFileSync(
    fileURLToPath(
      new URL(`../../../apps/apple/CupertinoSafariExtension/Resources/${name}`, import.meta.url),
    ),
    "utf8",
  );

/**
 * Both scripts, in manifest order. `content.js` extracts text through the
 * function `actions.js` defines, so evaluating it alone would test a capture
 * that can never happen in Safari.
 */
const ACTIONS = resource("actions.js");
const SOURCE = resource("content.js");

type Capture = {
  kind: string;
  url: string;
  title: string;
  text: string;
  html: string;
  textTruncated?: boolean;
  htmlTruncated?: boolean;
};

/** Enough microtask turns for a capture's answer to land. */
const flush = async () => {
  for (let i = 0; i < 20; i++) await Promise.resolve();
};

const bytes = (s: string) => Buffer.byteLength(s, "utf8");

/**
 * Evaluate content.js against a stub page.
 *
 * The stub is only as rich as the script actually is: `readableText` reads the
 * body's `innerText`, so a body that carries the text is enough.
 */
const boot = (
  initial: { title: string; text: string },
  opts: {
    /** How the background answers a capture; by default, stored. */
    store?: (message: Capture) => Promise<unknown>;
    html?: () => string;
  } = {},
) => {
  const page = { title: initial.title, text: initial.text, href: "https://x.com/i/article/1" };
  const captures: Capture[] = [];
  const polls: Record<string, unknown>[] = [];
  const observers: (() => void)[] = [];

  let now = 0;
  let seq = 0;
  const timers = new Map<number, { at: number; fn: () => void }>();

  const setTimeoutStub = (fn: () => void, ms: number) => {
    const id = ++seq;
    timers.set(id, { at: now + (ms || 0), fn });
    return id;
  };
  const clearTimeoutStub = (id: number) => void timers.delete(id);

  /** Run every timer due within `ms`, in time order, as a real clock would. */
  const advance = (ms: number) => {
    const until = now + ms;
    for (;;) {
      const due = [...timers.entries()]
        .filter(([, t]) => t.at <= until)
        .toSorted((a, b) => a[1].at - b[1].at)[0];
      if (!due) break;
      timers.delete(due[0]);
      now = due[1].at;
      due[1].fn();
    }
    now = until;
  };

  const body = {
    get innerText() {
      return page.text;
    },
  };

  const history: Record<string, unknown> = { pushState: () => {} };

  const context = createContext({
    crypto: webcrypto,
    TextEncoder,
    browser: {
      runtime: {
        getManifest: () => ({ version: "1.19.0" }),
        sendMessage: (message: Capture) => {
          if (message.kind === "capture") {
            captures.push(message);
            return opts.store ? opts.store(message) : Promise.resolve({ stored: true });
          }
          if (message.kind === "poll") polls.push(message);
          return Promise.resolve({ commands: [] });
        },
      },
    },
    document: {
      get title() {
        return page.title;
      },
      body,
      documentElement: {
        get outerHTML() {
          if (opts.html) return opts.html();
          return `<html><title>${page.title}</title><body>${page.text}</body></html>`;
        },
      },
      hidden: false,
    },
    location: {
      get href() {
        return page.href;
      },
    },
    history,
    MutationObserver: class {
      readonly cb: () => void;
      constructor(cb: () => void) {
        this.cb = cb;
      }
      observe() {
        observers.push(this.cb);
      }
      disconnect() {
        const i = observers.indexOf(this.cb);
        if (i !== -1) observers.splice(i, 1);
      }
    },
    addEventListener: () => {},
    setTimeout: setTimeoutStub,
    clearTimeout: clearTimeoutStub,
    window: {} as Record<string, unknown>,
  });

  runInContext(ACTIONS, context);
  runInContext(SOURCE, context);

  return {
    captures,
    polls,
    window: context.window as Record<string, unknown>,
    advance,
    /** Change what the page says, and tell anyone observing that it changed. */
    render(next: Partial<{ title: string; text: string }>) {
      Object.assign(page, next);
      for (const cb of observers.slice()) cb();
    },
    /** A single-page app route change: new URL, then pushState. */
    navigate(href: string) {
      page.href = href;
      (history.pushState as () => void)();
    },
  };
};

/** X's pre-boot shell, as it was actually captured. */
const SHELL = {
  title: "",
  text:
    "Something went wrong, but don’t fret — let’s give it another shot.\nTry again" +
    "⚠️ Some privacy related extensions may cause issues on x.com.",
};
const HYDRATED = { title: "Olivier (@mgcrea) / X", text: "The actual article body." };

describe("capture timing", () => {
  it("captures immediately, so a server-rendered page needs no wait", () => {
    const page = boot({ title: "Hacker News", text: "Top stories" });
    expect(page.captures).toHaveLength(1);
    expect(page.captures[0]!.text).toBe("Top stories");
  });

  /**
   * The regression. Before the settle watcher this was the ONLY capture the
   * page ever produced, and `read_page` returned X's shell for as long as the
   * tab stayed open.
   */
  it("captures again once a single-page app has rendered", () => {
    const page = boot(SHELL);
    expect(page.captures[0]!.text).toContain("Something went wrong");

    page.advance(300);
    page.render(HYDRATED);
    page.advance(2000);

    expect(page.captures.length).toBeGreaterThan(1);
    const last = page.captures.at(-1)!;
    expect(last.text).toBe(HYDRATED.text);
    expect(last.title).toBe(HYDRATED.title);
  });

  /**
   * A live timeline — video, ads, ticking timestamps — never goes quiet, so a
   * debounce on its own would wait forever on exactly the pages this is for.
   */
  it("captures at the deadline on a page that never stops changing", () => {
    const page = boot(SHELL);
    page.advance(300);
    page.render(HYDRATED);
    for (let i = 0; i < 60; i++) {
      page.advance(200);
      page.render({ text: `${HYDRATED.text} ${i}` });
    }

    expect(page.captures.length).toBeGreaterThan(1);
    expect(page.captures.at(-1)!.text).toContain(HYDRATED.text);
  });

  /**
   * The second regression, from Shopify's app-submission form. The app renders
   * its frame, then goes quiet while it FETCHES the form — longer than the
   * quiet window. The first settle watcher stopped at that first silence, so
   * the frame was the stored page for as long as the tab stayed open.
   */
  it("keeps watching past a quiet moment while the app is still fetching", () => {
    const page = boot({ title: "App Listing Submission", text: "" });
    page.render({ text: "Skip to content" });
    page.advance(1500); // the fetch: nothing moves for three quiet windows
    page.render({ text: "Skip to content\nApp name\nPrepaid Credits" });
    page.advance(1000);

    expect(page.captures.at(-1)!.text).toContain("Prepaid Credits");
  });

  it("stops watching at the deadline", () => {
    const page = boot({ title: "App", text: "Skip to content" });
    page.advance(11_000);
    const before = page.captures.length;
    page.render({ text: "rendered far too late for a capture" });
    page.advance(2000);
    expect(page.captures).toHaveLength(before);
  });

  /** A settle capture identical to the stored one is a round trip for nothing. */
  it("does not resend a page that never changed", async () => {
    const page = boot({ title: "Hacker News", text: "Top stories" });
    await flush();
    page.advance(30_000);
    expect(page.captures).toHaveLength(1);
  });

  it("captures the new route after an in-app navigation, once it has rendered", () => {
    const page = boot({ title: "Olivier (@mgcrea) / X", text: "profile" });
    page.advance(10_000);

    page.navigate("https://x.com/mgcrea/status/2097319903967539446");
    page.render({ title: "Olivier on X", text: "the post body" });
    page.advance(2000);

    const last = page.captures.at(-1)!;
    expect(last.url).toBe("https://x.com/mgcrea/status/2097319903967539446");
    expect(last.text).toBe("the post body");
  });
});

/**
 * The poll is how the handler learns which page load is asking, and a click is
 * routed to the load whose token its element id carries. A poll that named no
 * token — or a different one from the ids — would strand every click.
 */
describe("the poll", () => {
  it("names the page load that hands out this page's element ids", () => {
    const page = boot({ title: "Cart", text: "Checkout" });
    const token = page.window.cupertinoPageToken;

    expect(token).toMatch(/^[0-9a-f]{8}$/);
    expect(page.polls[0]).toMatchObject({
      kind: "poll",
      url: "https://x.com/i/article/1",
      page: token,
    });
  });
});

/**
 * Dedup trusts the store, not the send. `sendMessage` is asynchronous and does
 * not throw when the worker is asleep or the native write fails: it answers
 * `undefined` or `{ stored: false }` later. Counting the text as sent when the
 * message left meant a capture that was never stored was never retried either.
 */
describe("capture dedup", () => {
  const deferred = () => {
    const answers: Array<(value: unknown) => void> = [];
    return {
      store: () => new Promise((resolve) => answers.push(resolve)),
      /** Answer the capture sent `index`-th (0-based). */
      answer: async (index: number, value: unknown) => {
        answers[index]?.(value);
        await flush();
      },
    };
  };

  for (const [label, answer] of [
    ["answers stored: false", () => Promise.resolve({ stored: false })],
    ["answers nothing", () => Promise.resolve(undefined)],
    ["rejects", () => Promise.reject(new Error("worker gone"))],
  ] as const) {
    it(`sends an unchanged page again when the store ${label}`, async () => {
      const page = boot({ title: "Hacker News", text: "Top stories" }, { store: answer });
      await flush();
      page.advance(600);
      await flush();
      expect(page.captures.length).toBeGreaterThan(1);
      expect(page.captures.every((c) => c.text === "Top stories")).toBe(true);
    });
  }

  it("stops resending once a retry is stored", async () => {
    let stored = false;
    const page = boot(
      { title: "Hacker News", text: "Top stories" },
      { store: () => Promise.resolve({ stored }) },
    );
    await flush();
    stored = true;
    page.advance(600);
    await flush();
    const after = page.captures.length;
    expect(after).toBe(2);
    page.advance(30_000);
    await flush();
    expect(page.captures).toHaveLength(after);
  });

  it("ignores an answer about the route the page has left", async () => {
    const store = deferred();
    const page = boot({ title: "App", text: "Loading…" }, { store: store.store });
    page.navigate("https://x.com/next");
    // The previous route's capture is stored only now, after the move.
    await store.answer(0, { stored: true });
    page.advance(600);
    await flush();
    const next = page.captures.filter((c) => c.url === "https://x.com/next");
    expect(next.length).toBeGreaterThan(0);
    expect(next[0]!.text).toBe("Loading…");
  });

  it("lets the newest answer win when answers arrive out of order", async () => {
    const store = deferred();
    const page = boot({ title: "App", text: "first" }, { store: store.store });
    page.render({ text: "second" });
    page.advance(600);
    expect(page.captures.map((c) => c.text)).toEqual(["first", "second"]);

    await store.answer(1, { stored: true });
    await store.answer(0, { stored: true });
    // "second" is what the store holds; the late answer for "first" must not
    // make the page think otherwise and resend it.
    page.render({ text: "second" });
    page.advance(600);
    await flush();
    expect(page.captures).toHaveLength(2);
  });
});

/**
 * The handler keeps 256 KiB of text and 1 MiB of markup, by UTF-8 byte. Both
 * used to cross two IPC hops whole and be cut only on arrival; now they are
 * cut to the same budget before sending, and say so.
 */
describe("capture size caps", () => {
  const TEXT_CAP = 256 * 1024;
  const HTML_CAP = 1024 * 1024;

  it("sends a page under the caps untouched, flagged as whole", () => {
    const page = boot({ title: "Small", text: "é".repeat(1000) });
    const [first] = page.captures;
    expect(first!.text).toBe("é".repeat(1000));
    expect(first!.textTruncated).toBe(false);
    expect(first!.htmlTruncated).toBe(false);
  });

  it("cuts text at the byte cap, not the character count", () => {
    // Two bytes each: 140 000 characters is 280 000 bytes, over the cap
    // though far under it by length.
    const page = boot({ title: "Accents", text: "é".repeat(140_000) });
    const [first] = page.captures;
    expect(first!.textTruncated).toBe(true);
    expect(bytes(first!.text)).toBe(TEXT_CAP);
    expect(first!.text).toBe("é".repeat(TEXT_CAP / 2));
  });

  it("never splits a surrogate pair or a multibyte character", () => {
    // One ASCII byte then four-byte emoji: the cap falls inside an emoji.
    const text = `a${"😀".repeat(70_000)}`;
    const page = boot({ title: "Emoji", text });
    const [first] = page.captures;
    expect(first!.textTruncated).toBe(true);
    expect(bytes(first!.text)).toBeLessThanOrEqual(TEXT_CAP);
    expect(bytes(first!.text)).toBeGreaterThan(TEXT_CAP - 4);
    expect(first!.text).toBe(`a${"😀".repeat((TEXT_CAP - 1 - 3) / 4)}`);
    expect(Buffer.from(first!.text, "utf8").toString("utf8")).toBe(first!.text);
  });

  it("cuts markup at its own, larger cap", () => {
    const html = `<html><body>${"€".repeat(400_000)}</body></html>`;
    const page = boot({ title: "Big", text: "short" }, { html: () => html });
    const [first] = page.captures;
    expect(first!.text).toBe("short");
    expect(first!.textTruncated).toBe(false);
    expect(first!.htmlTruncated).toBe(true);
    expect(bytes(first!.html)).toBeLessThanOrEqual(HTML_CAP);
    expect(bytes(first!.html)).toBeGreaterThan(HTML_CAP - 3);
    expect(html.startsWith(first!.html)).toBe(true);
  });

  it("keeps markup exactly at the cap whole", () => {
    const html = "x".repeat(HTML_CAP);
    const page = boot({ title: "Edge", text: "t" }, { html: () => html });
    expect(page.captures[0]!.html).toHaveLength(HTML_CAP);
    expect(page.captures[0]!.htmlTruncated).toBe(false);
  });
});
