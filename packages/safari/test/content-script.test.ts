import { webcrypto } from "node:crypto";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { createContext, runInContext } from "node:vm";

import { describe, expect, it } from "vitest";

/**
 * The content script's pure functions, EXECUTED.
 *
 * Everything else about the extension is tested through the contract at the
 * container boundary, because the real content script only runs inside Safari
 * from a notarized build. This one file is different: `classifyField` is a pure
 * function over an element's attributes, and it is the single thing standing
 * between `page_elements` and somebody's password. A test that only asserted
 * the file parses would not have caught the bug this replaces — every text
 * field returned its value, `input[type=password]` included.
 *
 * So `actions.js` is evaluated in a `node:vm` against a hand-rolled DOM stub.
 * Not jsdom: this package depends on the MCP SDK and zod and nothing else, and
 * a DOM implementation pulled in for one file is a bad trade. The stub only has
 * to be as rich as `enumerate` actually is, which is not very.
 */

const SOURCE = readFileSync(
  fileURLToPath(
    new URL("../../../apps/apple/CupertinoSafariExtension/Resources/actions.js", import.meta.url),
  ),
  "utf8",
);

type Attrs = Record<string, string>;

/** The smallest thing `enumerate` will accept as an element. */
const el = (tag: string, attrs: Attrs = {}, extra: Record<string, unknown> = {}) => ({
  tagName: tag.toUpperCase(),
  getAttribute: (name: string) => attrs[name] ?? null,
  getBoundingClientRect: () => ({
    width: 100,
    height: 20,
    top: 0,
    left: 0,
    bottom: 20,
    right: 100,
  }),
  isContentEditable: false,
  isConnected: true,
  innerText: "",
  value: "",
  labels: [],
  href: null,
  ...extra,
});

/** A text node whose parent is an ordinary, visible, non-hidden element. */
const textNode = (value: string, parentAttrs: Attrs = {}) => ({
  nodeValue: value,
  parentElement: {
    ...el("span", parentAttrs),
    closest: (sel: string) =>
      (sel === "[contenteditable=true]" && parentAttrs.contenteditable === "true") ||
      (sel === '[aria-hidden="true"]' && parentAttrs["aria-hidden"] === "true")
        ? {}
        : null,
  },
});

/**
 * Evaluate actions.js against a stub DOM and return the command runner.
 *
 * The `TreeWalker` stub is the only interesting part: it applies the real
 * `acceptNode` filter the content script passes in, so the skip rules
 * (contenteditable, aria-hidden, script/style) are genuinely exercised rather
 * than assumed.
 */
const runWith = (opts: { elements?: unknown[]; nodes?: ReturnType<typeof textNode>[] }) => {
  const window: Record<string, unknown> = { innerHeight: 800, innerWidth: 1200 };
  const context = createContext({
    crypto: webcrypto,
    window,
    performance: { now: () => 4000 },
    NodeFilter: { SHOW_TEXT: 4, FILTER_ACCEPT: 1, FILTER_REJECT: 2 },
    document: {
      body: {},
      querySelectorAll: () => opts.elements ?? [],
      getElementById: () => null,
      createTreeWalker: (
        _root: unknown,
        _what: number,
        filter: { acceptNode: (n: unknown) => number },
      ) => {
        const queue = (opts.nodes ?? []).filter((n) => filter.acceptNode(n) === 1);
        let i = 0;
        return { nextNode: () => (i < queue.length ? queue[i++] : null) };
      },
    },
    getComputedStyle: () => ({ visibility: "visible", display: "block", opacity: "1" }),
  });
  runInContext(SOURCE, context);
  return window.cupertinoRunCommand as (c: unknown) => {
    ok: boolean;
    data: Record<string, never>;
    error?: string;
  };
};

/** Evaluate actions.js over a fixed element list and return what it hands out. */
const enumerateWith = (elements: unknown[], includeCodes: boolean) => {
  const window: Record<string, unknown> = { innerHeight: 800, innerWidth: 1200 };
  const context = createContext({
    crypto: webcrypto,
    window,
    document: {
      querySelectorAll: () => elements,
      getElementById: () => null,
    },
    getComputedStyle: () => ({ visibility: "visible", display: "block", opacity: "1" }),
  });
  runInContext(SOURCE, context);
  const run = window.cupertinoRunCommand as (c: unknown) => {
    ok: boolean;
    data: {
      elements: { label: string; value: string | null; redacted?: string; hasValue?: boolean }[];
    };
    error?: string;
  };
  const out = run({ action: "elements", limit: 50, includeCodes });
  expect(out.ok, out.error).toBe(true);
  return out.data.elements;
};

const only = (element: unknown, includeCodes = false) => enumerateWith([element], includeCodes)[0]!;

describe("credential fields", () => {
  /**
   * The flag is named for CODES. A password is not a code, and no setting turns
   * it back on — which is the property this whole table exists to pin.
   */
  it.each([
    ["type=password", el("input", { type: "password" }, { value: "hunter2" })],
    [
      "autocomplete current-password",
      el("input", { autocomplete: "current-password" }, { value: "hunter2" }),
    ],
    [
      "autocomplete new-password",
      el("input", { autocomplete: "new-password" }, { value: "hunter2" }),
    ],
    [
      "autocomplete cc-number",
      el("input", { autocomplete: "cc-number" }, { value: "4111111111111111" }),
    ],
    ["autocomplete cc-csc", el("input", { autocomplete: "cc-csc" }, { value: "737" })],
  ])("withholds %s even with codes allowed", (_name, element) => {
    for (const includeCodes of [false, true]) {
      const found = only(element, includeCodes);
      expect(found.value).toBeNull();
      expect(found.redacted).toBe("credential");
      expect(found.hasValue).toBe(true);
    }
  });

  /** `autocomplete` is a token list; a substring test would miss this one. */
  it("matches a cc token inside a multi-token autocomplete", () => {
    const found = only(
      el("input", { autocomplete: "section-a billing cc-number" }, { value: "4111" }),
    );
    expect(found.redacted).toBe("credential");
  });

  /** `autocomplete="off"` is on half the web and says nothing about secrecy. */
  it("does not treat autocomplete=off as a signal", () => {
    const found = only(el("input", { autocomplete: "off" }, { value: "tuesday" }));
    expect(found.value).toBe("tuesday");
    expect(found.redacted).toBeUndefined();
  });
});

describe("one-time-code fields", () => {
  const codeFields: [string, unknown][] = [
    [
      "autocomplete one-time-code",
      el("input", { autocomplete: "one-time-code" }, { value: "123456" }),
    ],
    ["name=otp", el("input", { name: "otp" }, { value: "123456" })],
    ["id=totp", el("input", { id: "totp" }, { value: "123456" })],
    [
      "placeholder in French",
      el("input", { placeholder: "Code de vérification" }, { value: "123456" }),
    ],
    [
      "aria-label security code",
      el("input", { "aria-label": "Security code" }, { value: "123456" }),
    ],
    ["2fa in the name", el("input", { name: "user_2fa_token" }, { value: "123456" })],
    [
      "short numeric shape",
      el("input", { maxlength: "6", inputmode: "numeric" }, { value: "123456" }),
    ],
    [
      "short field with a digit pattern",
      el("input", { maxlength: "6", pattern: "[0-9]*" }, { value: "123456" }),
    ],
  ];

  it.each(codeFields)("withholds %s when the setting is off", (_name, element) => {
    const found = only(element, false);
    expect(found.value).toBeNull();
    expect(found.redacted).toBe("code");
    expect(found.hasValue).toBe(true);
  });

  it.each(codeFields)("returns %s when the setting is on", (_name, element) => {
    const found = only(element, true);
    expect(found.value).toBe("123456");
    expect(found.redacted).toBeUndefined();
  });

  /** An empty code field is still redacted, and `hasValue` is how you tell. */
  it("reports an empty code field as unfilled rather than as absent", () => {
    const found = only(el("input", { autocomplete: "one-time-code" }, { value: "" }), false);
    expect(found.redacted).toBe("code");
    expect(found.hasValue).toBe(false);
  });
});

describe("ordinary fields", () => {
  it("returns a search box unchanged", () => {
    const found = only(el("input", { type: "search", name: "q" }, { value: "safari extension" }));
    expect(found.value).toBe("safari extension");
    expect(found.redacted).toBeUndefined();
  });

  it("returns a textarea unchanged", () => {
    const found = only(el("textarea", { name: "comment" }, { value: "looks good" }));
    expect(found.value).toBe("looks good");
  });

  /**
   * A long maxlength is not the short-numeric shape, so a phone number stays
   * readable. The rung is bounded at 8 precisely so this holds.
   */
  it("does not redact a long numeric field", () => {
    const found = only(
      el("input", { maxlength: "20", inputmode: "numeric" }, { value: "0612345678" }),
    );
    expect(found.value).toBe("0612345678");
  });
});

describe("the label path", () => {
  /**
   * `label()` used to fall through to `el.value`, which was a second door to
   * exactly the string `enumerate` withholds. It is now only consulted where
   * `value` genuinely IS the visible caption.
   */
  it("never names a field after its own secret", () => {
    const found = only(el("input", { type: "password", name: "password" }, { value: "hunter2" }));
    expect(found.label).not.toBe("hunter2");
  });

  it("still uses value as the caption of a submit button", () => {
    const found = only(el("input", { type: "submit" }, { value: "Buy now" }));
    expect(found.label).toBe("Buy now");
  });
});

/**
 * The assertion that survives someone adding a new field to the output.
 *
 * Every check above names a key; this one names none, so a future `title` or
 * `defaultValue` that happened to carry the secret would fail here and nowhere
 * else.
 */
describe("negative control", () => {
  it("puts no secret anywhere in the serialized payload", () => {
    const elements = [
      el("input", { type: "password", name: "password" }, { value: "PASSWORD-LEAKED" }),
      el("input", { autocomplete: "cc-number" }, { value: "CARDNUM-LEAKED" }),
      el("input", { autocomplete: "one-time-code" }, { value: "CODE-LEAKED" }),
    ];
    const json = JSON.stringify(enumerateWith(elements, false));
    expect(json).not.toContain("PASSWORD-LEAKED");
    expect(json).not.toContain("CARDNUM-LEAKED");
    expect(json).not.toContain("CODE-LEAKED");
  });

  /** With the setting on, the code appears and the credentials still do not. */
  it("releases only the code when the setting is on", () => {
    const elements = [
      el("input", { type: "password", name: "password" }, { value: "PASSWORD-LEAKED" }),
      el("input", { autocomplete: "one-time-code" }, { value: "CODE-LEAKED" }),
    ];
    const json = JSON.stringify(enumerateWith(elements, true));
    expect(json).not.toContain("PASSWORD-LEAKED");
    expect(json).toContain("CODE-LEAKED");
  });
});

/**
 * `findCodes` reports; it never judges.
 *
 * Every scoring decision lives in `extractCode` on the server, so what these
 * pin is the other half: that the right passages come back, that a number is
 * not sliced in half on its way out, and that the places a code must never be
 * read from are skipped.
 */
describe("findCodes", () => {
  const scan = (nodes: ReturnType<typeof textNode>[], limit?: number) => {
    const out = runWith({ nodes })({ action: "codes", limit });
    expect(out.ok, out.error).toBe(true);
    return out.data as unknown as {
      excerpts: { text: string; inView: boolean }[];
      truncated: boolean;
      scannedAt: string;
      pageAgeSeconds: number;
    };
  };

  it("returns the passage around a digit run", () => {
    const found = scan([textNode("Your verification code is 123456")]);
    expect(found.excerpts).toHaveLength(1);
    expect(found.excerpts[0]!.text).toBe("Your verification code is 123456");
  });

  it("ignores passages with no code-shaped digits", () => {
    expect(scan([textNode("Welcome back, Olivier")]).excerpts).toHaveLength(0);
    // Three digits is below the floor; nine is above it.
    expect(scan([textNode("only 123 left")]).excerpts).toHaveLength(0);
  });

  /** A compose box holds what the USER typed, which this lane does not read. */
  it("skips a contenteditable subtree", () => {
    const found = scan([textNode("my code is 123456", { contenteditable: "true" })]);
    expect(found.excerpts).toHaveLength(0);
  });

  it("skips an aria-hidden subtree", () => {
    const found = scan([textNode("code 123456", { "aria-hidden": "true" })]);
    expect(found.excerpts).toHaveLength(0);
  });

  /**
   * The boundary creep, which is the whole reason the window is not a plain
   * slice. A card number cut in half would reach the extractor as a fragment
   * its own disqualification would have caught in full.
   */
  it("does not slice a long number in half", () => {
    const padding = "x".repeat(400);
    const found = scan([textNode(`${padding} 4111 1111 1111 1111 ${padding}`)]);
    expect(found.excerpts[0]!.text).toContain("4111 1111 1111 1111");
  });

  /** The window must stay wider than the extractor's own keyword reach. */
  it("keeps a keyword 100 characters from the digits inside the excerpt", () => {
    const gap = "y".repeat(100);
    const found = scan([
      textNode(`${"x".repeat(400)} verification code ${gap} 123456 ${"x".repeat(400)}`),
    ]);
    expect(found.excerpts[0]!.text).toContain("verification code");
    expect(found.excerpts[0]!.text).toContain("123456");
  });

  it("caps the excerpt count and says so", () => {
    const nodes = Array.from({ length: 6 }, (_, i) => textNode(`code 12345${i}`));
    const found = scan(nodes, 3);
    expect(found.excerpts).toHaveLength(3);
    expect(found.truncated).toBe(true);
  });

  /** A frameset or XML document has no body; that is "nothing", not a failure. */
  it("returns an empty scan on a document with no body", () => {
    const window: Record<string, unknown> = { innerHeight: 800, innerWidth: 1200 };
    const context = createContext({
      crypto: webcrypto,
      window,
      performance: { now: () => 4000 },
      NodeFilter: { SHOW_TEXT: 4, FILTER_ACCEPT: 1, FILTER_REJECT: 2 },
      document: { body: null, querySelectorAll: () => [], getElementById: () => null },
      getComputedStyle: () => ({ visibility: "visible", display: "block", opacity: "1" }),
    });
    runInContext(SOURCE, context);
    const run = window.cupertinoRunCommand as (c: unknown) => {
      ok: boolean;
      data: { excerpts: [] };
    };
    const out = run({ action: "codes" });
    expect(out.ok).toBe(true);
    expect(out.data.excerpts).toHaveLength(0);
  });

  /** `pageAgeSeconds` bounds the age from above; the stub clock makes it 4 s. */
  it("reports when it scanned and how old the page is", () => {
    const found = scan([textNode("code 123456")]);
    expect(found.pageAgeSeconds).toBe(4);
    expect(Date.parse(found.scannedAt)).toBeGreaterThan(0);
  });
});

/** Run one command against a fixed element list, with the whole result back. */
const commandWith = (elements: unknown[], command: Record<string, unknown>) => {
  const window: Record<string, unknown> = { innerHeight: 800, innerWidth: 1200 };
  const context = createContext({
    crypto: webcrypto,
    window,
    document: { querySelectorAll: () => elements, getElementById: () => null },
    getComputedStyle: () => ({ visibility: "visible", display: "block", opacity: "1" }),
  });
  runInContext(SOURCE, context);
  const run = window.cupertinoRunCommand as (c: unknown) => {
    ok: boolean;
    data: { elements: Record<string, unknown>[] };
    error?: string;
  };
  const out = run({ action: "elements", limit: 50, includeCodes: false, ...command });
  expect(out.ok, out.error).toBe(true);
  return out.data.elements;
};

/**
 * Reading a form, which is what the Shopify listing review needed and could
 * not do: every checkbox came back `value: null`, radios were reported as
 * checkboxes, and two disabled boxes were missing altogether.
 */
describe("form state", () => {
  it("reports whether a checkbox is ticked", () => {
    const [on, off] = commandWith(
      [
        el("input", { type: "checkbox" }, { checked: true }),
        el("input", { type: "checkbox" }, { checked: false }),
      ],
      {},
    );
    expect(on).toMatchObject({ kind: "checkbox", checked: true });
    expect(off).toMatchObject({ kind: "checkbox", checked: false });
  });

  it("reports a radio as a radio, with its state", () => {
    const [found] = commandWith([el("input", { type: "radio" }, { checked: true })], {});
    expect(found).toMatchObject({ kind: "radio", checked: true });
  });

  it("reports a tri-state box as mixed rather than rounding it", () => {
    const [found] = commandWith(
      [el("input", { type: "checkbox" }, { checked: false, indeterminate: true })],
      {},
    );
    expect(found?.checked).toBe("mixed");
  });

  it("reads an ARIA checkbox, switch and radio from aria-checked", () => {
    const found = commandWith(
      [
        el("div", { role: "checkbox", "aria-checked": "true" }),
        el("div", { role: "switch", "aria-checked": "false" }),
        el("div", { role: "radio", "aria-checked": "true" }),
      ],
      {},
    );
    expect(found.map((f) => [f.kind, f.checked])).toEqual([
      ["checkbox", true],
      ["checkbox", false],
      ["radio", true],
    ]);
  });

  it("lists a disabled control and marks it, instead of dropping it", () => {
    const [found] = commandWith(
      [el("input", { type: "checkbox" }, { checked: false, disabled: true })],
      {},
    );
    expect(found).toMatchObject({ kind: "checkbox", checked: false, disabled: true });
  });

  it("marks aria-disabled the same way", () => {
    const [found] = commandWith([el("button", { "aria-disabled": "true" })], {});
    expect(found?.disabled).toBe(true);
  });

  it("carries no disabled key on an ordinary control", () => {
    const [found] = commandWith([el("button")], {});
    expect(found).not.toHaveProperty("disabled");
  });

  /** Disabled is on screen; zero-size is not. Only the second is still dropped. */
  it("still drops an element nobody can see", () => {
    const hidden = el("input", { type: "checkbox" });
    hidden.getBoundingClientRect = () => ({
      width: 0,
      height: 0,
      top: 0,
      left: 0,
      bottom: 0,
      right: 0,
    });
    expect(commandWith([hidden], {})).toEqual([]);
  });

  it("reports the option text a select shows", () => {
    const [found] = commandWith(
      [el("select", { name: "category" }, { selectedOptions: [{ label: "Gift cards" }] })],
      {},
    );
    expect(found).toMatchObject({ kind: "select", value: "Gift cards" });
  });

  /** The redaction must not have a hole shaped like the one kind it never looked at. */
  it("withholds a card field that happens to be a select", () => {
    const [found] = commandWith(
      [
        el(
          "select",
          { autocomplete: "cc-exp-month" },
          { selectedOptions: [{ label: "SELECT-LEAKED" }] },
        ),
      ],
      {},
    );
    expect(found?.redacted).toBe("credential");
    expect(JSON.stringify(found)).not.toContain("SELECT-LEAKED");
  });
});

describe("value truncation", () => {
  const long = "x".repeat(250);

  it("says when a value was cut, and how long it really is", () => {
    const [found] = commandWith([el("textarea", {}, { value: long })], {});
    expect(found).toMatchObject({ valueTruncated: true, valueLength: 250 });
    expect(String(found?.value)).toHaveLength(200);
  });

  it("returns the whole value under a raised cap, with no flag", () => {
    const [found] = commandWith([el("textarea", {}, { value: long })], { maxValueChars: 1000 });
    expect(found?.value).toBe(long);
    expect(found).not.toHaveProperty("valueTruncated");
  });

  /** A value cut by the page's own maxlength is whole as far as we are concerned. */
  it("does not flag a value that fits", () => {
    const [found] = commandWith([el("input", {}, { value: "x".repeat(62) })], {});
    expect(found).not.toHaveProperty("valueTruncated");
  });
});

/** The live read `read_page` now tries before the capture. */
describe("read", () => {
  const readWith = (command: Record<string, unknown>) => {
    const window: Record<string, unknown> = {};
    const context = createContext({
      crypto: webcrypto,
      window,
      location: { href: "https://apps.example/form" },
      document: {
        title: "App Listing Submission",
        body: { innerText: "Skip to content\n\n\n\nApp name   Prepaid Credits" },
        documentElement: { outerHTML: "<html><body>form</body></html>" },
      },
    });
    runInContext(SOURCE, context);
    const run = window.cupertinoRunCommand as (c: unknown) => {
      ok: boolean;
      data: Record<string, unknown>;
      error?: string;
    };
    const out = run({ action: "read", ...command });
    expect(out.ok, out.error).toBe(true);
    return { data: out.data, shared: window.cupertinoReadableText };
  };

  /**
   * From the live body, never a clone: a detached node is not rendered, and
   * its `innerText` is then its `textContent` — no line breaks between blocks,
   * and every CSS-hidden label kept. The stub offers no `cloneNode`, so a
   * return to the clone fails here.
   */
  it("returns the laid-out text of the live body, whitespace collapsed", () => {
    const { data } = readWith({ format: "text", maxChars: 1000 });
    expect(data).toMatchObject({
      url: "https://apps.example/form",
      title: "App Listing Submission",
      format: "text",
      content: "Skip to content\n\nApp name Prepaid Credits",
      truncated: false,
    });
    expect(typeof data.readAt).toBe("string");
  });

  it("returns the html when asked", () => {
    const { data } = readWith({ format: "html", maxChars: 1000 });
    expect(data).toMatchObject({ format: "html", content: "<html><body>form</body></html>" });
  });

  it("clips to the cap in the page, and says how much there was", () => {
    const { data } = readWith({ format: "text", maxChars: 4 });
    expect(data).toMatchObject({ content: "Skip", truncated: true, totalChars: 41 });
  });

  /** content.js stores captures through this, so the two cannot disagree. */
  it("exposes the extraction for the capture to share", () => {
    const { shared } = readWith({});
    expect(typeof shared).toBe("function");
  });
});

/**
 * `fill`, executed against the thing that broke it: React's value tracker.
 *
 * React defines its own `value` accessor on each input INSTANCE, records every
 * value written through it, and on `input` calls `onChange` only when the DOM
 * disagrees with that record. The stand-in below does exactly that, so a fill
 * that writes `el.value` directly — the first version — shows the text and
 * changes nothing React knows about.
 */
describe("fill", () => {
  class FakeEvent {
    readonly type: string;
    constructor(type: string) {
      this.type = type;
    }
  }

  /** Enumerate, then fill the first element by the id the enumeration handed out. */
  const runFill = (elements: unknown[], text: string) => {
    const window: Record<string, unknown> = { innerHeight: 800, innerWidth: 1200 };
    const context = createContext({
      crypto: webcrypto,
      window,
      Event: FakeEvent,
      document: { querySelectorAll: () => elements, getElementById: () => null },
      getComputedStyle: () => ({ visibility: "visible", display: "block", opacity: "1" }),
    });
    runInContext(SOURCE, context);
    const run = window.cupertinoRunCommand as (c: unknown) => {
      ok: boolean;
      data: Record<string, unknown>;
      error?: string;
    };
    const listed = run({ action: "elements", limit: 50 }) as {
      ok: boolean;
      data: { elements: { id: string }[] };
    };
    expect(listed.ok).toBe(true);
    return run({ action: "fill", elementId: listed.data.elements[0]!.id, text });
  };

  /** Browser-like DOM behaviour an element needs for `fill` to act on it. */
  const acting = (events: string[]) => ({
    scrollIntoView: () => {},
    focus: () => {},
    dispatchEvent: (e: FakeEvent) => void events.push(e.type),
  });

  /** An input the way React leaves it: a native prototype accessor, and its own on top. */
  const reactInput = (initial: string) => {
    const dom = { value: initial };
    const proto = {};
    Object.defineProperty(proto, "value", {
      get: () => dom.value,
      set: (v: string) => void (dom.value = String(v)),
    });
    const node: Record<string, unknown> = Object.assign(Object.create(proto) as object, {
      ...el("textarea"),
      ...acting([]),
    });
    delete node.value;

    let tracked = initial;
    const onChange: string[] = [];
    Object.defineProperty(node, "value", {
      get: () => dom.value,
      set: (v: string) => {
        tracked = String(v);
        dom.value = String(v);
      },
    });
    node.dispatchEvent = (e: FakeEvent) => {
      if (e.type === "input" && tracked !== dom.value) {
        tracked = dom.value;
        onChange.push(dom.value);
      }
    };
    return { node, dom, onChange };
  };

  it("reaches React's onChange, not just the DOM", () => {
    const input = reactInput("old details");
    const out = runFill([input.node], "new details");

    expect(out.ok, out.error).toBe(true);
    expect(input.dom.value).toBe("new details");
    expect(input.onChange).toEqual(["new details"]);
  });

  it("still fills an ordinary field that has no framework on it", () => {
    const events: string[] = [];
    const plain = { ...el("input", { name: "q" }), ...acting(events) };
    const out = runFill([plain], "hello");

    expect(out.ok, out.error).toBe(true);
    expect(plain.value).toBe("hello");
    expect(events).toEqual(["input", "change"]);
  });

  /** A date, time or number input: the browser keeps "" in place of a value it cannot parse. */
  const parsing = (
    type: string,
    initial: string,
    keep: RegExp | ((v: string) => string),
    events: string[],
  ) => {
    const dom = { value: initial };
    const proto = {};
    Object.defineProperty(proto, "value", {
      get: () => dom.value,
      set: (v: string) =>
        void (dom.value = typeof keep === "function" ? keep(v) : keep.test(v) ? v : ""),
    });
    const node: Record<string, unknown> = Object.assign(Object.create(proto) as object, {
      ...el("input", { type }),
      ...acting(events),
    });
    delete node.value;
    dom.value = initial;
    node.type = type;
    return { node, dom };
  };

  it("refuses a value the field would discard, and leaves what was there", () => {
    const events: string[] = [];
    const date = parsing("date", "2026-01-31", /^\d{4}-\d\d-\d\d$/, events);
    const out = runFill([date.node], "12/25/2026");

    expect(out.ok).toBe(false);
    expect(out.error).toContain("YYYY-MM-DD");
    expect(date.dom.value).toBe("2026-01-31");
    expect(events).toEqual([]);
  });

  it("fills one in the format it takes, and clears it when asked", () => {
    const date = parsing("date", "2026-01-31", /^\d{4}-\d\d-\d\d$/, []);
    expect(runFill([date.node], "2026-12-25").ok).toBe(true);
    expect(date.dom.value).toBe("2026-12-25");
    expect(runFill([date.node], "").ok).toBe(true);
    expect(date.dom.value).toBe("");
  });

  /** A colour or range input: the browser keeps a value of its own in place of one it cannot use. */
  const swapping = (type: string, initial: string, keep: (v: string) => string) => {
    const events: string[] = [];
    const { node, dom } = parsing(type, initial, keep, events);
    return { node: Object.assign(node, { min: "0", max: "10", step: "1" }), dom, events };
  };
  const color = () =>
    swapping("color", "#336699", (v) => (/^#[0-9a-f]{6}$/i.test(v) ? v.toLowerCase() : "#000000"));
  const range = () =>
    swapping("range", "3", (v) => {
      const n = v.trim() === "" ? Number.NaN : Number(v);
      return String(Number.isNaN(n) ? 5 : Math.round(Math.min(10, Math.max(0, n))));
    });

  it.each([
    ["a colour it cannot read", color, "blue-ish", "#rrggbb"],
    ["a slider value that is no number", range, "loud", "0 to 10"],
    ["a slider value past its end", range, "40", "0 to 10"],
    ["an emptied slider, which cannot be empty", range, "", "0 to 10"],
  ])("refuses %s, which the browser would swap for its own", (_, make, text, hint) => {
    const field = make();
    const before = field.dom.value;
    const out = runFill([field.node], text);
    expect(out.ok).toBe(false);
    expect(out.error).toContain(hint);
    expect(field.dom.value).toBe(before);
    expect(field.events).toEqual([]);
  });

  it.each([
    ["a colour", color, "#FF8800", "#ff8800"],
    ["black", color, "#000000", "#000000"],
    ["a slider", range, "7.0", "7"],
  ])("fills %s it can use", (_, make, text, kept) => {
    const field = make();
    expect(runFill([field.node], text).ok).toBe(true);
    expect(field.dom.value).toBe(kept);
  });

  const select = (events: string[], options: Record<string, unknown>[]) => ({
    ...el("select", { name: "category" }),
    ...acting(events),
    options,
    selectedOptions: [],
    selectedIndex: -1,
  });
  const OPTIONS = [
    { label: "Choose one", value: "" },
    { label: "Gift cards", value: "gift_cards" },
    { label: "Discounts", value: "discounts" },
    { label: "Loyalty", value: "loyalty", disabled: true },
  ];

  it("chooses a select option by the text a person sees", () => {
    const events: string[] = [];
    const s = select(events, OPTIONS);
    const out = runFill([s], "Discounts");

    expect(out.ok, out.error).toBe(true);
    expect(s.selectedIndex).toBe(2);
    expect(out.data.chose).toBe("Discounts");
    expect(events).toContain("change");
  });

  it("accepts the option's hidden value too", () => {
    const s = select([], OPTIONS);
    expect(runFill([s], "gift_cards").ok).toBe(true);
    expect(s.selectedIndex).toBe(1);
  });

  it("names the real options instead of guessing at a near miss", () => {
    const s = select([], OPTIONS);
    const out = runFill([s], "Discount");

    expect(out.ok).toBe(false);
    expect(out.error).toContain('"Discounts"');
    expect(s.selectedIndex).toBe(-1);
  });

  it("refuses a disabled option", () => {
    const out = runFill([select([], OPTIONS)], "Loyalty");
    expect(out.ok).toBe(false);
    expect(out.error).toContain("disabled");
  });

  it.each(["checkbox", "radio"])("sends a %s to click rather than typing into it", (type) => {
    const events: string[] = [];
    const box: Record<string, unknown> = {
      ...el("input", { type }, { checked: false }),
      ...acting(events),
    };
    const out = runFill([box], "true");

    expect(out.ok).toBe(false);
    expect(out.error).toContain("click");
    expect(box.checked).toBe(false);
    expect(events).toEqual([]);
  });

  /**
   * The write would SUCCEED on these, which is the problem: a link, a button or
   * a clickable div takes `el.value = text` without complaint, nothing visible
   * changes, and the old answer was `{filled}` for a field that does not exist.
   */
  it.each([
    ["link", el("a", { href: "/checkout" })],
    ["button", el("button")],
    ["role=button div", el("div", { role: "button" })],
    ["div with an onclick", el("div", { onclick: "go()" })],
  ])("refuses a %s, which has nothing to type into", (_, node) => {
    const events: string[] = [];
    const target: Record<string, unknown> = { ...node, ...acting(events) };
    const out = runFill([target], "hello");

    expect(out.ok).toBe(false);
    expect(out.error).toContain("not a field");
    expect(out.error).toContain("click it");
    expect(target.value).toBe("");
    expect(events).toEqual([]);
  });

  it("refuses a disabled field, as the page would a person", () => {
    const events: string[] = [];
    const field = { ...el("input", {}, { disabled: true }), ...acting(events) };
    const out = runFill([field], "x");

    expect(out.ok).toBe(false);
    expect(out.error).toContain("disabled");
    expect(field.value).toBe("");
  });
});

/**
 * File fields, as a drop zone builds them: the input hidden (`display: none`,
 * so no box), the zone around it visible, the label reached by
 * `aria-labelledby`. This is the INPI Guichet unique's attachment step, and
 * react-dropzone's markup generally.
 */
const NO_BOX = () => ({ width: 0, height: 0, top: 0, left: 0, bottom: 0, right: 0 });

const pdf = (name: string, text = "%PDF-1.7") => ({
  name,
  type: "application/pdf",
  lastModified: 1_700_000_000_000,
  data: Buffer.from(text).toString("base64"),
});

describe("file fields", () => {
  class FakeEvent {
    readonly type: string;
    constructor(type: string) {
      this.type = type;
    }
  }
  class FakeDataTransfer {
    readonly files: File[] = [];
    readonly items = { add: (f: File) => void this.files.push(f) };
  }

  /** A hidden file input inside a visible zone, and what it saw. */
  const dropZone = (attrs: Attrs = {}, extra: Record<string, unknown> = {}) => {
    const events: string[] = [];
    const zone = el(
      "div",
      { role: "presentation" },
      {
        innerText: "Faites glisser votre document ou parcourez",
        parentElement: { tagName: "BODY" },
        scrollIntoView: () => {},
      },
    );
    const input: Record<string, unknown> = {
      ...el("input", { type: "file", accept: "application/pdf", ...attrs }),
      getBoundingClientRect: NO_BOX,
      parentElement: zone,
      files: [],
      multiple: true,
      dispatchEvent: (e: FakeEvent) => void events.push(e.type),
      ...extra,
    };
    return { input, zone, events };
  };

  const page = (elements: unknown[], labels: Record<string, string> = {}) => {
    const window: Record<string, unknown> = { innerHeight: 800, innerWidth: 1200 };
    const context = createContext({
      crypto: webcrypto,
      window,
      Event: FakeEvent,
      DataTransfer: FakeDataTransfer,
      File,
      atob,
      document: {
        querySelectorAll: () => elements,
        getElementById: (id: string) => (id in labels ? { innerText: labels[id] } : null),
      },
      getComputedStyle: () => ({ visibility: "visible", display: "block", opacity: "1" }),
    });
    runInContext(SOURCE, context);
    const run = window.cupertinoRunCommand as (c: unknown) => {
      ok: boolean;
      data: Record<string, unknown> & { elements: Record<string, unknown>[] };
      error?: string;
    };
    const listed = run({ action: "elements", limit: 50 });
    expect(listed.ok, listed.error).toBe(true);
    return { run, elements: listed.data.elements };
  };

  it("lists the hidden input of a visible drop zone, by its label", () => {
    const { input } = dropZone({ "aria-labelledby": "pj-bilan" });
    const { elements } = page([input], { "pj-bilan": "Comptes annuels" });

    expect(elements).toHaveLength(1);
    expect(elements[0]).toMatchObject({
      kind: "file",
      label: "Comptes annuels",
      accept: "application/pdf",
      multiple: true,
      inView: true,
      value: null,
    });
  });

  it("names an unlabelled input by its zone's text", () => {
    const { input } = dropZone();
    const { elements } = page([input]);
    expect(elements[0]!.label).toBe("Faites glisser votre document ou parcourez");
  });

  it("does not list a file input nothing visible holds", () => {
    const { input, zone } = dropZone();
    zone.getBoundingClientRect = NO_BOX;
    expect(page([input]).elements).toEqual([]);
  });

  it("attaches the files and fires the events the picker fires", () => {
    const { input, events } = dropZone({ "aria-labelledby": "pj" });
    const { run, elements } = page([input], { pj: "Liasse fiscale" });
    const out = run({
      action: "fill",
      elementId: elements[0]!.id,
      files: [pdf("liasse-2019.pdf", "hello")],
    });

    expect(out.ok, out.error).toBe(true);
    expect(out.data).toMatchObject({ label: "Liasse fiscale", attached: ["liasse-2019.pdf"] });
    const files = input.files as File[];
    expect(files.map((f) => [f.name, f.type, f.size])).toEqual([
      ["liasse-2019.pdf", "application/pdf", 5],
    ]);
    expect(events).toEqual(["input", "change"]);
  });

  it("refuses a file the field does not accept, and attaches nothing", () => {
    const { input, events } = dropZone();
    const { run, elements } = page([input]);
    const out = run({
      action: "fill",
      elementId: elements[0]!.id,
      files: [{ ...pdf("photo.jpg"), type: "image/jpeg" }],
    });

    expect(out.ok).toBe(false);
    expect(out.error).toContain("application/pdf");
    expect(out.error).toContain('"photo.jpg"');
    expect(input.files).toEqual([]);
    expect(events).toEqual([]);
  });

  it.each([
    [".pdf", { name: "a.PDF", type: "" }, true],
    ["image/*", { name: "a.png", type: "image/png" }, true],
    ["image/*", { name: "a.pdf", type: "application/pdf" }, false],
    [".png, .jpg", { name: "a.jpg", type: "image/jpeg" }, true],
    ["*/*", { name: "a.pdf", type: "application/pdf" }, true],
    ["*", { name: "a.xyz", type: "" }, true],
    ["image/jpg", { name: "a.jpg", type: "image/jpeg" }, true],
    ["application/x-zip-compressed", { name: "a.zip", type: "application/zip" }, true],
    ["image/jpg", { name: "a.png", type: "image/png" }, false],
  ])("reads accept=%j as the picker does for %j", (accept, file, taken) => {
    const { input } = dropZone({ accept });
    const { run, elements } = page([input]);
    const out = run({
      action: "fill",
      elementId: elements[0]!.id,
      files: [{ ...pdf(file.name), type: file.type }],
    });
    expect(out.ok, out.error).toBe(taken);
  });

  it("refuses a second file in a single-file field", () => {
    const { input } = dropZone({}, { multiple: false });
    const { run, elements } = page([input]);
    const out = run({
      action: "fill",
      elementId: elements[0]!.id,
      files: [pdf("a.pdf"), pdf("b.pdf")],
    });
    expect(out.ok).toBe(false);
    expect(out.error).toContain("takes one file");
  });

  it("sends text for a file field back to `files`", () => {
    const { input } = dropZone();
    const { run, elements } = page([input]);
    const out = run({ action: "fill", elementId: elements[0]!.id, text: "/Users/x/a.pdf" });
    expect(out.ok).toBe(false);
    expect(out.error).toContain("`files`");
  });

  it("refuses files for anything that is not a file field", () => {
    const field = { ...el("input", { name: "q" }), scrollIntoView: () => {}, focus: () => {} };
    const { run, elements } = page([field]);
    const out = run({ action: "fill", elementId: elements[0]!.id, files: [pdf("a.pdf")] });
    expect(out.ok).toBe(false);
    expect(out.error).toContain('kind "file"');
  });
});

/**
 * Two tabs on the same URL, which is the case that clicked the wrong button.
 *
 * Every content script numbered its elements from 1 and a command found its
 * tab by URL, so `click e12` from tab A's enumeration could be claimed by tab B
 * and click B's own `e12` — irreversibly, with nothing in the result to say
 * which tab had acted. Each instance now draws a page token at load and puts it
 * in every id it hands out. The handler routes on that token, and these tests
 * pin the half that does not depend on routing being right: a page refuses
 * anything minted by a different load, so a misrouted command is an error and
 * never a click.
 *
 * Two `node:vm` contexts are two content-script instances — two isolated
 * worlds, each with its own element list, exactly as Safari runs them.
 */
describe("page tokens", () => {
  const CART = "https://shop.example/cart";

  type Run = (c: unknown) => { ok: boolean; data: Record<string, unknown>; error?: string };

  /** One tab: actions.js loaded over its own page, its button counting clicks. */
  const tab = (name: string, clicks: string[], href = CART) => {
    const button = {
      ...el("button", {}, { innerText: name }),
      scrollIntoView: () => {},
      click: () => void clicks.push(name),
    };
    const window: Record<string, unknown> = { innerHeight: 800, innerWidth: 1200 };
    const context = createContext({
      crypto: webcrypto,
      window,
      location: { href },
      document: { querySelectorAll: () => [button], getElementById: () => null },
      getComputedStyle: () => ({ visibility: "visible", display: "block", opacity: "1" }),
    });
    runInContext(SOURCE, context);
    const run = window.cupertinoRunCommand as Run;
    const listed = run({ action: "elements", limit: 50 });
    expect(listed.ok, listed.error).toBe(true);
    const elements = listed.data.elements as unknown as { id: string; label: string }[];
    return {
      run,
      token: window.cupertinoPageToken as string,
      page: listed.data.page as unknown as string,
      id: elements[0]!.id,
    };
  };

  it("gives each page load its own token, and puts it in every id", () => {
    const a = tab("Buy", []);
    const b = tab("Delete account", []);

    expect(a.token).toMatch(/^[0-9a-f]{8}$/);
    expect(b.token).toMatch(/^[0-9a-f]{8}$/);
    expect(a.token).not.toBe(b.token);
    // The same element number on both, which is exactly what used to collide.
    expect(a.id).toBe(`${a.token}-e1`);
    expect(b.id).toBe(`${b.token}-e1`);
    // And said once in the answer, so a caller need not parse an id for it.
    expect(a.page).toBe(a.token);
  });

  /** The bug, as the server now sends it: a click addressed to A's page load. */
  it("refuses a click minted on page A when page B is the one that receives it", () => {
    const clicks: string[] = [];
    const a = tab("Buy", clicks);
    const b = tab("Delete account", clicks);
    const command = { action: "click", url: CART, page: a.token, elementId: a.id };

    const onB = b.run(command);
    expect(onB.ok).toBe(false);
    expect(onB.error).toContain("different page load");
    expect(clicks).toEqual([]);

    const onA = a.run(command);
    expect(onA.ok, onA.error).toBe(true);
    expect(onA.data.clicked).toBe(a.id);
    expect(clicks).toEqual(["Buy"]);
  });

  /**
   * Without the command's `page` too. The id alone carries its load, so even a
   * command that lost its routing token cannot reach B's element of the same
   * number — the lookup never sees it.
   */
  it.each(["click", "fill"])("refuses A's id on B by the id alone, for a %s", (action) => {
    const clicks: string[] = [];
    const a = tab("Buy", clicks);
    const b = tab("Delete account", clicks);

    const out = b.run({ action, elementId: a.id, text: "x" });
    expect(out.ok).toBe(false);
    expect(out.error).toContain("different page load");
    expect(clicks).toEqual([]);
  });

  it("does not answer to a bare element number", () => {
    const clicks: string[] = [];
    const a = tab("Buy", clicks);

    const out = a.run({ action: "click", elementId: "e1" });
    expect(out.ok).toBe(false);
    expect(out.error).toContain("not an element id");
    expect(clicks).toEqual([]);
  });

  /**
   * The token pins the tab; the URL is what the caller believes it shows. A
   * single-page app that has moved on since the enumeration is the ordinary
   * way the two disagree, and the click is refused with the page's real URL
   * rather than landing on whatever the route now renders.
   */
  it("refuses a click when its page has moved to another URL", () => {
    const clicks: string[] = [];
    const a = tab("Buy", clicks, "https://shop.example/cart/confirm");

    const out = a.run({ action: "click", url: CART, page: a.token, elementId: a.id });
    expect(out.ok).toBe(false);
    expect(out.error).toContain("now at https://shop.example/cart/confirm");
    expect(clicks).toEqual([]);
  });
});

const ids = (out: { data: Record<string, never> }) =>
  (out.data.elements as unknown as { id: string }[]).map((e) => e.id);

/**
 * An id lasts as long as its element, not as long as the last list.
 *
 * The first version cleared every handle on each enumeration. On Bing
 * Webmaster Tools a caller listed "Sitemap URL", filled it, listed "Submit" to
 * find the button, and the field's id was then refused — with an error that
 * blamed a navigation that never happened.
 */
describe("element ids", () => {
  type Run = (c: unknown) => { ok: boolean; data: Record<string, never>; error?: string };

  const page = (elements: Record<string, unknown>[]) => {
    const window: Record<string, unknown> = { innerHeight: 800, innerWidth: 1200 };
    const context = createContext({
      crypto: webcrypto,
      window,
      location: { href: "https://www.bing.com/webmasters/sitemaps" },
      document: { querySelectorAll: () => elements, getElementById: () => null },
      getComputedStyle: () => ({ visibility: "visible", display: "block", opacity: "1" }),
    });
    runInContext(SOURCE, context);
    return { run: window.cupertinoRunCommand as Run, token: window.cupertinoPageToken as string };
  };

  const button = (name: string, clicks: string[] = []) => ({
    ...el("button", {}, { innerText: name }),
    scrollIntoView: () => {},
    click: () => void clicks.push(name),
  });

  it.each(["radio", "checkbox"])("uses a visible label for a hidden native %s", (type) => {
    const calls: string[] = [];
    const caption = el(
      "label",
      {},
      { innerText: "Yes", scrollIntoView: () => calls.push("scroll") },
    );
    const input = el(
      "input",
      { type },
      {
        labels: [caption],
        checked: false,
        getBoundingClientRect: () => ({ width: 0, height: 0 }),
        click: () => calls.push("click"),
      },
    );
    const { run } = page([input]);
    const list = run({ action: "elements", kind: type, limit: 10 });
    expect(list.data.elements).toMatchObject([
      { kind: type, label: "Yes", checked: false, inView: true },
    ]);
    const [elementId] = ids(list);
    expect(run({ action: "click", elementId }).ok).toBe(true);
    expect(calls).toEqual(["scroll", "click"]);
    caption.getBoundingClientRect = () => ({ ...input.getBoundingClientRect(), width: 0 });
    expect(ids(run({ action: "elements", limit: 10 }))).toEqual([]);
    expect(run({ action: "click", elementId }).ok).toBe(false);
  });

  it("finds custom listbox options by label and refuses disabled choices", () => {
    const calls: string[] = [];
    const choice = (name: string, disabled: string) =>
      el(
        "li",
        { role: "option", "aria-disabled": disabled },
        { innerText: name, scrollIntoView: () => {}, click: () => calls.push(name) },
      );
    const { run } = page([choice("Select One", "true"), choice("France", "false")]);
    const [disabled] = ids(run({ action: "elements", kind: "option", limit: 10 }));
    const [elementId] = ids(run({ action: "elements", kind: "option", query: "france", limit: 1 }));
    expect(run({ action: "click", elementId: disabled }).ok).toBe(false);
    expect(run({ action: "click", elementId }).ok).toBe(true);
    expect(calls).toEqual(["France"]);
  });

  /* A disabled fieldset disables what is in it, and only `:disabled` says so. */
  it.each([
    ["itself", { disabled: true }],
    ["by its fieldset", { disabled: false, matches: (sel: string) => sel === ":disabled" }],
  ])("refuses to click a button disabled %s, which the browser would ignore", (_how, off) => {
    const clicks: string[] = [];
    const { run } = page([
      el(
        "button",
        {},
        { innerText: "Pay", scrollIntoView: () => {}, click: () => clicks.push("Pay"), ...off },
      ),
    ]);
    const listed = run({ action: "elements", limit: 10 });
    expect(listed.data.elements).toMatchObject([{ label: "Pay", disabled: true }]);
    const out = run({ action: "click", elementId: ids(listed)[0] });
    expect(out.ok).toBe(false);
    expect(out.error).toMatch(/disabled.*not clicked/);
    expect(clicks).toEqual([]);
  });

  it("clicks a button only marked aria-disabled, and says it was marked", () => {
    const clicks: string[] = [];
    const { run } = page([
      el(
        "button",
        { "aria-disabled": "true" },
        { innerText: "Pay", scrollIntoView: () => {}, click: () => clicks.push("Pay") },
      ),
    ]);
    const [elementId] = ids(run({ action: "elements", limit: 10 }));
    const out = run({ action: "click", elementId });
    expect(out.data).toMatchObject({ label: "Pay", markedDisabled: true });
    expect(clicks).toEqual(["Pay"]);
  });

  it("keeps an element's id when the page is listed again, through a different filter", () => {
    const clicks: string[] = [];
    const { run } = page([button("Sitemap URL", clicks), button("Submit", clicks)]);

    const [field] = ids(run({ action: "elements", limit: 10, query: "Sitemap" }));
    const [submit] = ids(run({ action: "elements", limit: 10, query: "Submit" }));
    expect(field).not.toBe(submit);
    // The whole list hands out the same two ids again, not two new ones.
    expect(ids(run({ action: "elements", limit: 10 }))).toEqual([field, submit]);

    const out = run({ action: "click", elementId: field });
    expect(out.ok, out.error).toBe(true);
    expect(clicks).toEqual(["Sitemap URL"]);
  });

  it("says an element was removed, rather than blaming a navigation", () => {
    const gone = button("Close");
    const elements: Record<string, unknown>[] = [gone, button("Submit")];
    const { run } = page(elements);
    const [id] = ids(run({ action: "elements", limit: 10 }));

    gone.isConnected = false;
    elements.splice(0, 1);
    // Before and after the next enumeration retires it: the same answer.
    expect(run({ action: "click", elementId: id }).error).toContain("no longer in the page");
    run({ action: "elements", limit: 10 });
    expect(run({ action: "click", elementId: id }).error).toContain("no longer in the page");
  });

  it("answers to an element's id again once the page puts it back", () => {
    const clicks: string[] = [];
    const moved = button("Submit", clicks);
    const elements: Record<string, unknown>[] = [moved];
    const { run } = page(elements);
    const [id] = ids(run({ action: "elements", limit: 10 }));

    moved.isConnected = false;
    elements.splice(0, 1);
    run({ action: "elements", limit: 10 });
    moved.isConnected = true;
    elements.push(moved);
    expect(ids(run({ action: "elements", limit: 10 }))).toEqual([id]);

    const out = run({ action: "click", elementId: id });
    expect(out.ok, out.error).toBe(true);
    expect(clicks).toEqual(["Submit"]);
  });

  it("says plainly when an id was never handed out", () => {
    const { run, token } = page([button("Submit")]);
    run({ action: "elements", limit: 10 });

    const out = run({ action: "click", elementId: `${token}-e99` });
    expect(out.ok).toBe(false);
    expect(out.error).toContain("never handed that id out");
    expect(out.error).not.toContain("navigation");
  });

  it("names the clicked button as it was, and what it reads now", () => {
    const submit = button("Submit");
    submit.click = () => void (submit.innerText = "Submitting");
    const { run } = page([submit]);
    const [id] = ids(run({ action: "elements", limit: 10 }));

    expect(run({ action: "click", elementId: id }).data).toMatchObject({
      label: "Submit",
      labelAfter: "Submitting",
    });
  });

  it("carries no labelAfter when the label did not change", () => {
    const { run } = page([button("Copy")]);
    const [id] = ids(run({ action: "elements", limit: 10 }));
    expect(run({ action: "click", elementId: id }).data.labelAfter).toBeUndefined();
  });

  /** Fluent UI's sidebar: an icon-font glyph, then the caption over two lines. */
  it("gives a label on one line, without icon glyphs", () => {
    const link = el("a", {}, { innerText: "\nAI Performance\nBETA", href: "https://x/ai" });
    expect(only(link).label).toBe("AI Performance BETA");
  });
});

const labels = (out: { data: Record<string, never> }) =>
  (out.data.elements as unknown as { label: string }[]).map((e) => e.label);

const form = (opts: { valid?: boolean; invalid?: unknown[] } = {}) => {
  const submitted: string[] = [];
  const f = {
    action: "https://shop.example/pay",
    method: "post",
    checkValidity: () => opts.valid !== false,
    elements: opts.invalid ?? [],
    requestSubmit: () => void submitted.push("submit"),
  };
  return { f, submitted };
};

/**
 * The three additions that keep a long form cheap to work with: filters on
 * the enumeration, a cheap "is this text on the page yet" for wait_for, and
 * a submit that goes through the form rather than a synthetic Enter key,
 * which a page sees as untrusted and ignores.
 */
describe("filters, find and submit", () => {
  type Run = (c: unknown) => { ok: boolean; data: Record<string, never>; error?: string };

  const page = (opts: { elements?: unknown[]; text?: string; href?: string }) => {
    const window: Record<string, unknown> = { innerHeight: 800, innerWidth: 1200 };
    const context = createContext({
      crypto: webcrypto,
      window,
      location: { href: opts.href ?? "https://shop.example/checkout" },
      document: {
        title: "Checkout",
        querySelectorAll: () => opts.elements ?? [],
        getElementById: () => null,
        body: { innerText: opts.text ?? "" },
      },
      getComputedStyle: () => ({ visibility: "visible", display: "block", opacity: "1" }),
    });
    runInContext(SOURCE, context);
    return window.cupertinoRunCommand as Run;
  };

  const button = (name: string, extra: Record<string, unknown> = {}) =>
    el("button", {}, { innerText: name, ...extra });
  const offscreen = {
    getBoundingClientRect: () => ({
      width: 100,
      height: 20,
      top: 2000,
      left: 0,
      bottom: 2020,
      right: 100,
    }),
  };

  it("filters by label before the cap, so a match past the first few is still found", () => {
    const run = page({ elements: [button("Cancel"), button("Back"), button("Save draft")] });
    const out = run({ action: "elements", limit: 1, query: "SAVE" });
    expect(out.ok, out.error).toBe(true);
    expect(labels(out)).toEqual(["Save draft"]);
    expect(out.data.filtered).toBe(true);
  });

  it("filters by kind", () => {
    const run = page({ elements: [button("Pay"), el("input", { "aria-label": "Email" })] });
    expect(labels(run({ action: "elements", limit: 10, kind: "textfield" }))).toEqual(["Email"]);
  });

  it("keeps only what is on screen when asked", () => {
    const run = page({ elements: [button("Top"), button("Footer link", offscreen)] });
    expect(labels(run({ action: "elements", limit: 10, inViewOnly: true }))).toEqual(["Top"]);
  });

  it("does not claim to have filtered an unfiltered list", () => {
    const run = page({ elements: [button("Pay")] });
    expect(run({ action: "elements", limit: 10 }).data.filtered).toBeUndefined();
  });

  it("finds text on the page, whatever its case, and returns the passage", () => {
    const run = page({ text: "Thanks!\n\nYour order is CONFIRMED. Number 4411." });
    const out = run({ action: "find", text: "order is confirmed" });
    expect(out.ok, out.error).toBe(true);
    expect(out.data).toMatchObject({ found: true, url: "https://shop.example/checkout" });
    expect(String(out.data.excerpt)).toContain("Your order is CONFIRMED");
  });

  /** Laid-out text breaks lines between blocks; the caller means the words. */
  it("matches words that the layout put on separate lines", () => {
    const run = page({ text: "Known sitemaps\n1\nSitemaps with errors\n0" });
    const out = run({ action: "find", text: "known  sitemaps 1" });
    expect(out.data).toMatchObject({ found: true });
    expect(String(out.data.excerpt)).toContain("Known sitemaps 1");
  });

  it("says plainly when the text is not there", () => {
    const run = page({ text: "Processing your payment..." });
    expect(run({ action: "find", text: "confirmed" }).data).toMatchObject({ found: false });
  });

  it("submits the form a field belongs to, the way pressing Enter would", () => {
    const { f, submitted } = form();
    const field = el("input", { "aria-label": "Card name" }, { form: f });
    const run = page({ elements: [field] });
    const id = (
      run({ action: "elements", limit: 10 }).data.elements as unknown as { id: string }[]
    )[0]!.id;
    const out = run({ action: "submit", elementId: id, url: "https://shop.example/checkout" });
    expect(out.ok, out.error).toBe(true);
    expect(submitted).toEqual(["submit"]);
    expect(out.data).toMatchObject({
      submitted: id,
      action: "https://shop.example/pay",
      method: "post",
    });
  });

  it("refuses an element outside any form, and points at click", () => {
    const run = page({ elements: [button("Next", { form: null, closest: () => null })] });
    const id = (
      run({ action: "elements", limit: 10 }).data.elements as unknown as { id: string }[]
    )[0]!.id;
    const out = run({ action: "submit", elementId: id });
    expect(out.ok).toBe(false);
    expect(out.error).toContain("click");
  });

  it("does not submit a form that fails its own validation, and names the fields", () => {
    const email = el(
      "input",
      { "aria-label": "Email" },
      { validity: { valid: false }, validationMessage: "Please fill out this field." },
    );
    const { f, submitted } = form({ valid: false, invalid: [email] });
    const field = el("input", { "aria-label": "Name" }, { form: f });
    const run = page({ elements: [field] });
    const id = (
      run({ action: "elements", limit: 10 }).data.elements as unknown as { id: string }[]
    )[0]!.id;
    const out = run({ action: "submit", elementId: id });
    expect(out.ok).toBe(false);
    expect(submitted).toEqual([]);
    expect(out.error).toContain("Email");
    expect(out.error).toContain("Please fill out this field.");
  });

  it("reports the form's address even when a field is named action", () => {
    const { f } = form();
    // A hidden <input name="action"> shadows form.action with the element.
    const shadowed = {
      ...f,
      action: el("input", { name: "action" }),
      method: el("input", { name: "method" }),
      getAttribute: (n: string) => ({ action: "/pay", method: "post" })[n] ?? null,
    };
    const run = page({ elements: [el("input", {}, { form: shadowed })] });
    const id = (
      run({ action: "elements", limit: 10 }).data.elements as unknown as { id: string }[]
    )[0]!.id;
    const out = run({ action: "submit", elementId: id });
    expect(out.ok, out.error).toBe(true);
    expect(out.data).toMatchObject({ action: "/pay", method: "post" });
  });

  it("clicks the form's default button, as Enter does, when it has one", () => {
    const { f, submitted } = form();
    const clicks: string[] = [];
    const pay = el(
      "button",
      { type: "submit" },
      { innerText: "Pay now", click: () => void clicks.push("Pay now") },
    );
    const withButton = { ...f, elements: [el("input", {}), pay] };
    const run = page({ elements: [el("input", { "aria-label": "Card" }, { form: withButton })] });
    const id = (
      run({ action: "elements", limit: 10 }).data.elements as unknown as { id: string }[]
    )[0]!.id;
    const out = run({ action: "submit", elementId: id });
    expect(out.ok, out.error).toBe(true);
    expect(clicks).toEqual(["Pay now"]);
    expect(submitted).toEqual([]);
    expect(out.data).toMatchObject({ via: "button", button: "Pay now" });
  });

  it("does nothing, and says so, when the default button is disabled", () => {
    const { f, submitted } = form();
    const clicks: string[] = [];
    const pay = el(
      "button",
      { type: "submit", disabled: "" },
      { innerText: "Pay", disabled: true, click: () => void clicks.push("Pay") },
    );
    const run = page({ elements: [el("input", {}, { form: { ...f, elements: [pay] } })] });
    const id = (
      run({ action: "elements", limit: 10 }).data.elements as unknown as { id: string }[]
    )[0]!.id;
    const out = run({ action: "submit", elementId: id });
    expect(out.ok).toBe(false);
    expect(out.error).toContain("disabled");
    expect(clicks).toEqual([]);
    expect(submitted).toEqual([]);
  });

  it("submits a novalidate form without its own validation, as the browser would", () => {
    const { f, submitted } = form({ valid: false });
    const run = page({ elements: [el("input", {}, { form: { ...f, noValidate: true } })] });
    const id = (
      run({ action: "elements", limit: 10 }).data.elements as unknown as { id: string }[]
    )[0]!.id;
    expect(run({ action: "submit", elementId: id }).ok).toBe(true);
    expect(submitted).toEqual(["submit"]);
  });

  it("keeps the match inside the excerpt when lower-casing changes the text's length", () => {
    const run = page({ text: "İ".repeat(200) + " Order confirmed." });
    const out = run({ action: "find", text: "order confirmed" });
    expect(String(out.data.excerpt)).toContain("Order confirmed");
  });

  it("does not call a filtered list truncated when nothing else matched", () => {
    const run = page({ elements: [button("Cancel"), button("Save"), button("Back")] });
    const out = run({ action: "elements", limit: 1, query: "save" });
    expect(labels(out)).toEqual(["Save"]);
    expect(out.data.truncated).toBe(false);
  });

  it("refuses to submit when the page has moved to another URL", () => {
    const { f, submitted } = form();
    const run = page({
      elements: [el("input", {}, { form: f })],
      href: "https://shop.example/done",
    });
    const id = (
      run({ action: "elements", limit: 10 }).data.elements as unknown as { id: string }[]
    )[0]!.id;
    const out = run({ action: "submit", elementId: id, url: "https://shop.example/checkout" });
    expect(out.ok).toBe(false);
    expect(submitted).toEqual([]);
  });
});

/** The label of what has focus in a `key` test page. */
const focusedLabel = (doc: Record<string, unknown>): string =>
  (doc.activeElement as { getAttribute: (n: string) => string }).getAttribute("aria-label");

/** The id `elements` hands out for the element labelled `label`. */
const idLabelled = (run: (c: unknown) => { data: Record<string, never> }, label: string): string =>
  (
    run({ action: "elements", limit: 10 }).data.elements as unknown as {
      id: string;
      label: string;
    }[]
  ).find((e) => e.label === label)!.id;

/**
 * Keys. A content script's KeyboardEvent is untrusted, so the browser runs no
 * default action for it: Tab would move nothing. `key` sends the events for the
 * page's own handlers and performs Tab's focus move itself.
 */
describe("key", () => {
  type Run = (c: unknown) => { ok: boolean; data: Record<string, never>; error?: string };

  class FakeKeyboardEvent {
    type: string;
    key: string;
    shiftKey: boolean;
    defaultPrevented = false;
    constructor(type: string, init: { key: string; shiftKey: boolean }) {
      this.type = type;
      this.key = init.key;
      this.shiftKey = init.shiftKey;
    }
    get keyCode() {
      return 0;
    }
    preventDefault() {
      this.defaultPrevented = true;
    }
  }

  type Seen = { on: string; type: string; key: string; keyCode: number; shift: boolean };

  const page = (
    build: (doc: { activeElement: unknown }, seen: Seen[]) => Record<string, unknown>[],
  ) => {
    const seen: Seen[] = [];
    const window: Record<string, unknown> = { innerHeight: 800, innerWidth: 1200 };
    const body = { tagName: "BODY", dispatchEvent: () => true };
    const doc: Record<string, unknown> = { activeElement: body, body };
    const elements = build(doc as { activeElement: unknown }, seen);
    elements.forEach((e, i) => {
      e.compareDocumentPosition = (other: unknown) => {
        const j = elements.indexOf(other as Record<string, unknown>);
        return j > i ? 4 : 2;
      };
    });
    Object.assign(doc, {
      querySelectorAll: () => elements,
      getElementById: () => null,
    });
    const context = createContext({
      crypto: webcrypto,
      window,
      location: { href: "https://shop.example/checkout" },
      document: doc,
      KeyboardEvent: FakeKeyboardEvent,
      getComputedStyle: () => ({ visibility: "visible", display: "block", opacity: "1" }),
    });
    runInContext(SOURCE, context);
    return { run: window.cupertinoRunCommand as Run, seen, doc, body };
  };

  const field = (
    name: string,
    doc: { activeElement: unknown },
    seen: Seen[],
    extra: Record<string, unknown> = {},
    attrs: Attrs = {},
  ) => {
    const self: Record<string, unknown> = el(
      "input",
      { "aria-label": name, ...attrs },
      {
        tabIndex: 0,
        scrollIntoView: () => {},
        focus: () => {
          doc.activeElement = self;
        },
        blur: () => {
          if (doc.activeElement === self) doc.activeElement = (doc as { body?: unknown }).body;
        },
        dispatchEvent: (e: FakeKeyboardEvent) => {
          seen.push({ on: name, type: e.type, key: e.key, keyCode: e.keyCode, shift: e.shiftKey });
          return !e.defaultPrevented;
        },
        ...extra,
      },
    );
    return self;
  };

  it("moves focus to the next field on Tab, and names where it landed", () => {
    const { run, seen, doc } = page((d, log) => [
      field("Email", d, log),
      field("Password", d, log, {}, { type: "password" }),
    ]);
    const email = idLabelled(run, "Email");
    const out = run({ action: "key", key: "Tab", elementId: email });
    expect(out.ok).toBe(true);
    expect(focusedLabel(doc)).toBe("Password");
    expect(out.data).toMatchObject({
      pressed: "Tab",
      focusMoved: true,
      sentTo: { id: email, label: "Email" },
      focused: { label: "Password", kind: "textfield" },
    });
    // keydown where the key was pressed, keyup where focus ended, as for a person.
    expect(seen.map((s) => [s.on, s.type, s.keyCode])).toEqual([
      ["Email", "keydown", 9],
      ["Password", "keyup", 9],
    ]);
  });

  it("moves backwards on Shift+Tab, from whatever has focus", () => {
    const { run, doc } = page((d, log) => [field("A", d, log), field("B", d, log)]);
    run({ action: "key", key: "Tab" });
    expect(focusedLabel(doc)).toBe("A");
    run({ action: "key", key: "Tab" });
    const out = run({ action: "key", key: "Tab", shift: true });
    expect(out.data).toMatchObject({ pressed: "Shift+Tab", focused: { label: "A" } });
  });

  it("skips disabled fields and tabindex -1, and honours a positive tabindex first", () => {
    const { run, doc } = page((d, log) => [
      field("First", d, log),
      field("Off", d, log, { disabled: true }),
      field("Hidden", d, log, { tabIndex: -1 }),
      field("Last", d, log),
      field("Jump", d, log, { tabIndex: 1 }),
    ]);
    run({ action: "key", key: "Tab" });
    expect(focusedLabel(doc)).toBe("Jump");
    run({ action: "key", key: "Tab" });
    expect(focusedLabel(doc)).toBe("First");
    run({ action: "key", key: "Tab" });
    expect(focusedLabel(doc)).toBe("Last");
  });

  it("leaves focus alone when the page cancels the Tab", () => {
    const { run, doc } = page((d, log) => [
      field("Combo", d, log, {
        dispatchEvent: (e: FakeKeyboardEvent) => {
          log.push({ on: "Combo", type: e.type, key: e.key, keyCode: e.keyCode, shift: false });
          if (e.type === "keydown") e.preventDefault();
          return !e.defaultPrevented;
        },
      }),
      field("Next", d, log),
    ]);
    const out = run({ action: "key", key: "Tab", elementId: idLabelled(run, "Combo") });
    expect(out.data).toMatchObject({
      prevented: true,
      focusMoved: false,
      focused: { label: "Combo" },
    });
    expect(focusedLabel(doc)).toBe("Combo");
  });

  it("sends Escape to the page's handler with the keyCode old handlers read", () => {
    const { run, seen } = page((d, log) => [field("Search", d, log)]);
    const out = run({ action: "key", key: "Escape", elementId: idLabelled(run, "Search") });
    expect(out.ok).toBe(true);
    expect(out.data.focusMoved).toBeUndefined();
    expect(seen.map((s) => [s.type, s.key, s.keyCode])).toEqual([
      ["keydown", "Escape", 27],
      ["keyup", "Escape", 27],
    ]);
  });

  it("fires keypress for Enter, between keydown and keyup", () => {
    const { run, seen } = page((d, log) => [field("Message", d, log)]);
    run({ action: "key", key: "Enter", elementId: idLabelled(run, "Message") });
    expect(seen.map((s) => s.type)).toEqual(["keydown", "keypress", "keyup"]);
  });

  it("refuses a key it does not press, naming the ones it does", () => {
    const { run } = page((d, log) => [field("A", d, log)]);
    const out = run({ action: "key", key: "Backspace" });
    expect(out.ok).toBe(false);
    expect(out.error).toContain("Tab, Enter, Escape");
  });
});
