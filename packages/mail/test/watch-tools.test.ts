import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { DatabaseSync } from "node:sqlite";

import { isPassive } from "@mgcrea/mcp-apple-core";
import { Client, InMemoryTransport } from "@modelcontextprotocol/client";
import { afterAll, afterEach, beforeAll, describe, expect, it, vi } from "vitest";

import { MAIL_SURFACE, MailNotRunningError } from "../src/client/errors.js";
import type { OsascriptRunner } from "../src/client/osascript.js";
import { loadConfig } from "../src/config.js";
import { createServer } from "../src/server.js";
import { mailEventAdapter } from "../src/tools/events.js";

/**
 * The watch tools, over a real Envelope Index fixture.
 *
 * Nothing here reaches a real Mail: the runner is canned and the index is a
 * temp file built from the captured DDL.
 */
const DDL = readFileSync(join(import.meta.dirname, "fixtures", "envelope-index.sql"), "utf8");
const UUID = "98AC2C3D-408C-47E4-8FE4-6E64D1F58E99";

const ACCOUNTS = [
  {
    id: UUID,
    name: "iCloud",
    enabled: true,
    accountType: "iCloud",
    emailAddresses: ["me@icloud.com"],
    fullName: "Me",
    directory: null,
    messageCaching: null,
    mailboxes: ["INBOX", "Archive", "Sent Messages"],
  },
];

/**
 * Answers `LIST_ACCOUNTS` like the real prelude does while Mail is closed:
 * with `MailNotRunningError`, whether or not the answer is canned.
 */
const runner = (open: () => boolean = () => true): OsascriptRunner => ({
  run: vi.fn(async (script: string) => {
    if (!script.includes("a.emailAddresses()")) return [];
    if (!open()) throw new MailNotRunningError(MAIL_SURFACE);
    return ACCOUNTS;
  }) as OsascriptRunner["run"],
});

let dir: string;
let dbPath: string;

beforeAll(() => {
  dir = mkdtempSync(join(tmpdir(), "mcp-apple-mail-watch-tools-"));
  dbPath = join(dir, "Envelope Index");
  const db = new DatabaseSync(dbPath);
  db.exec(DDL);
  db.exec(`
    INSERT INTO mailboxes (ROWID, url, total_count, unread_count) VALUES
      (1, 'imap://${UUID}/INBOX', 0, 0),
      (2, 'imap://${UUID}/Archive', 0, 0);
    INSERT INTO subjects (ROWID, subject) VALUES (1, 'Hello');
    INSERT INTO addresses (ROWID, address, comment) VALUES (1, 'sam@example.com', 'Sam');
    INSERT INTO messages
      (ROWID, message_id, global_message_id, sender, subject_prefix, subject, date_sent, date_received,
       mailbox, flags, read, flagged, deleted, size, conversation_id)
    VALUES (101, 0, 7001, 1, NULL, 1, 1790000000, 1790000005, 1, 0, 0, 0, 0, 100, 900);
  `);
  db.close();
});

afterAll(() => rmSync(dir, { recursive: true, force: true }));

type Extra = { isMailRunning?: () => Promise<boolean>; osascript?: OsascriptRunner };

const build = (env: NodeJS.ProcessEnv, extra: Extra = {}) => {
  const config = loadConfig({ APPLE_MAIL_ENVELOPE_INDEX: dbPath, ...env });
  return createServer({
    config,
    osascript: extra.osascript ?? runner(),
    era: "modern",
    ...(extra.isMailRunning ? { isMailRunning: extra.isMailRunning } : {}),
  });
};

/** Every connection a test opens, closed after it so no watcher outlives the temp dir. */
const opened: Client[] = [];
afterEach(async () => {
  while (opened.length) await opened.pop()?.close();
});

const connect = async (env: NodeJS.ProcessEnv, extra: Extra = {}) => {
  const created = build(env, extra);
  const client = new Client({ name: "test", version: "0" });
  const [a, b] = InMemoryTransport.createLinkedPair();
  await Promise.all([created.server.connect(a), client.connect(b)]);
  opened.push(client);
  return { client, mail: created.client, server: created.server, watches: created.watches };
};

type Result = Awaited<ReturnType<Client["callTool"]>>;
const textOf = (r: Result): string => (r.content as { text: string }[])[0]?.text ?? "";
const json = (r: Result) => JSON.parse(textOf(r));
const names = async (c: Client) => (await c.listTools()).tools.map((t) => t.name);

const ON = { APPLE_MAIL_ALLOW_WATCHES: "1" };
const running = async () => true;
const closed = async () => false;

describe("the allowWatches gate", () => {
  it("lists neither tool, and declares no subscribe, with the gate off", async () => {
    const { client } = await connect({});
    const tools = await names(client);
    expect(tools).not.toContain("apple_mail_watch");
    expect(tools).not.toContain("apple_mail_unwatch");
    expect(client.getServerCapabilities()?.resources?.subscribe).toBeUndefined();
  });

  it("lists both tools with the gate on, even with prompts off", async () => {
    const { client } = await connect({ ...ON, APPLE_MAIL_EXPOSE_PROMPTS: "0" });
    const tools = await names(client);
    expect(tools).toContain("apple_mail_watch");
    expect(tools).toContain("apple_mail_unwatch");
    expect(client.getServerCapabilities()?.resources?.subscribe).toBe(true);
  });

  it("marks both readOnly, with writes off", async () => {
    const { client } = await connect(ON);
    const { tools } = await client.listTools();
    for (const n of ["apple_mail_watch", "apple_mail_unwatch"]) {
      expect(tools.find((t) => t.name === n)?.annotations?.readOnlyHint).toBe(true);
    }
  });

  it("opens nothing on a server that never sees a watch call", async () => {
    const { client, mail } = await connect(ON);
    const index = vi.spyOn(mail, "index");
    const locate = vi.spyOn(mail, "locate");
    const accounts = vi.spyOn(mail, "accounts");
    await client.listTools();
    expect(index).not.toHaveBeenCalled();
    expect(locate).not.toHaveBeenCalled();
    expect(accounts).not.toHaveBeenCalled();
  });
});

describe("apple_mail_watch", () => {
  it("refuses an empty filter, naming from and domains", async () => {
    const { client } = await connect(ON, { isMailRunning: running });
    const res = await client.callTool({ name: "apple_mail_watch", arguments: {} });
    expect(res.isError).toBe(true);
    expect(textOf(res)).toMatch(/from/);
    expect(textOf(res)).toMatch(/domains/);
  });

  it("returns a handle, its uri and the starting cursor", async () => {
    const { client } = await connect(ON, { isMailRunning: running });
    const res = await client.callTool({
      name: "apple_mail_watch",
      arguments: { from: ["Sam@Example.com"] },
    });
    expect(res.isError).toBeFalsy();
    const out = json(res);
    expect(out.watch).toMatch(/^w_/);
    expect(out.uri).toBe(`cupertino://mail/watch/${out.watch}`);
    expect(out.cursor).toBe(101);
    expect(out.filter).toEqual({ from: ["sam@example.com"], domains: [], mailboxes: "default" });
    expect(out.note).toBeUndefined();
  });

  it("shares one setup between two concurrent watches", async () => {
    const { client, mail } = await connect(ON, { isMailRunning: running });
    const index = vi.spyOn(mail, "index");
    const [one, two] = await Promise.all([
      client.callTool({ name: "apple_mail_watch", arguments: { domains: ["a.com"] } }),
      client.callTool({ name: "apple_mail_watch", arguments: { domains: ["b.com"] } }),
    ]);
    expect(one.isError).toBeFalsy();
    expect(two.isError).toBeFalsy();
    expect(json(one).watch).not.toBe(json(two).watch);
    // One setup asks the client for its index once, to check it opens and is not
    // immutable; the watch then reads through a handle of its own. A setup per watch
    // would make it two.
    expect(index).toHaveBeenCalledTimes(1);
  });

  it("refuses when the index only opens immutable, naming the WAL", async () => {
    const { client } = await connect(
      { ...ON, APPLE_MAIL_INDEX_MODE: "immutable" },
      { isMailRunning: running },
    );
    const res = await client.callTool({
      name: "apple_mail_watch",
      arguments: { domains: ["example.com"] },
    });
    expect(res.isError).toBe(true);
    expect(textOf(res)).toContain("WAL");
  });

  it("refuses with the index's own reason when it cannot be opened", async () => {
    const missing = join(dir, "missing", "Envelope Index");
    const { client, mail } = await connect(
      { ...ON, APPLE_MAIL_ENVELOPE_INDEX: missing },
      { isMailRunning: running },
    );
    const res = await client.callTool({
      name: "apple_mail_watch",
      arguments: { domains: ["example.com"] },
    });
    expect(res.isError).toBe(true);
    expect(mail.indexError).toBeTruthy();
    expect(textOf(res)).toContain(mail.indexError!);
  });

  it("scopes to mailboxes through the resolver search uses", async () => {
    const { client } = await connect(ON, { isMailRunning: running });
    const out = json(
      await client.callTool({
        name: "apple_mail_watch",
        arguments: { domains: ["example.com"], mailboxes: ["Archive"] },
      }),
    );
    expect(out.filter.mailboxes).toEqual(["Archive"]);
  });

  it("names an unknown mailbox in the error", async () => {
    const { client } = await connect(ON, { isMailRunning: running });
    const res = await client.callTool({
      name: "apple_mail_watch",
      arguments: { domains: ["example.com"], mailboxes: ["Nowhere"] },
    });
    expect(res.isError).toBe(true);
    expect(textOf(res)).toContain("Nowhere");
  });

  it.each(["Junk", "Sent Messages", "[Gmail]/Trash", "Drafts"])(
    "refuses %s, which can never fire, and says why",
    async (name) => {
      const { client } = await connect(ON, { isMailRunning: running });
      const res = await client.callTool({
        name: "apple_mail_watch",
        arguments: { domains: ["example.com"], mailboxes: [name] },
      });
      expect(res.isError).toBe(true);
      expect(textOf(res)).toContain(name);
      expect(textOf(res)).toMatch(/never|excluded/i);
    },
  );

  it("bounds the mailboxes it takes", async () => {
    const { client } = await connect(ON, { isMailRunning: running });
    const res = await client.callTool({
      name: "apple_mail_watch",
      arguments: {
        domains: ["example.com"],
        mailboxes: Array.from({ length: 21 }, (_, i) => `Box ${i}`),
      },
    });
    expect(res.isError).toBe(true);
    expect(textOf(res)).toMatch(/20/);
  });

  it("allows watches with different mailboxes on one connection", async () => {
    const { client } = await connect(ON, { isMailRunning: running });
    const one = json(
      await client.callTool({
        name: "apple_mail_watch",
        arguments: { domains: ["a.com"], mailboxes: ["Archive"] },
      }),
    );
    const two = json(
      await client.callTool({ name: "apple_mail_watch", arguments: { domains: ["b.com"] } }),
    );
    expect(one.filter.mailboxes).toEqual(["Archive"]);
    expect(two.filter.mailboxes).toBe("default");
  });

  it("stops its watches when the server closes", async () => {
    const { client, server, watches } = await connect(ON, { isMailRunning: running });
    await client.callTool({ name: "apple_mail_watch", arguments: { domains: ["a.com"] } });
    expect(watches?.count).toBe(1);
    await server.close();
    expect(watches?.count).toBe(0);
  });
});

describe("apple_mail_watch while Mail is closed", () => {
  it("sets a watch with no mailboxes, and returns the note", async () => {
    const { client } = await connect(ON, {
      isMailRunning: closed,
      osascript: runner(() => false),
    });
    const res = await client.callTool({
      name: "apple_mail_watch",
      arguments: { domains: ["example.com"] },
    });
    expect(res.isError).toBeFalsy();
    const out = json(res);
    expect(out.watch).toMatch(/^w_/);
    expect(out.cursor).toBe(101);
    expect(out.note).toMatch(/Mail has to be running/);
  });

  it("refuses mailboxes, saying names cannot be resolved until Mail is running", async () => {
    const { client } = await connect(ON, {
      isMailRunning: closed,
      osascript: runner(() => false),
    });
    const res = await client.callTool({
      name: "apple_mail_watch",
      arguments: { domains: ["example.com"], mailboxes: ["Archive"] },
    });
    expect(res.isError).toBe(true);
    expect(textOf(res)).toMatch(/mailbox names/i);
    expect(textOf(res)).toMatch(/until Mail is running/);
  });

  it("still fails for a real reason when Mail is running", async () => {
    // Mail is running by `pgrep`, yet the account listing fails: that is not "closed".
    const failing: OsascriptRunner = {
      run: vi.fn(async () => {
        throw new Error("boom");
      }) as OsascriptRunner["run"],
    };
    const { client } = await connect(ON, { isMailRunning: running, osascript: failing });
    const res = await client.callTool({
      name: "apple_mail_watch",
      arguments: { domains: ["example.com"] },
    });
    expect(res.isError).toBe(true);
  });
});

describe("apple_mail_watch refusals", () => {
  // Events share these refusals and say "subscription"; a watch's stay word for word.
  const refuse = async (
    args: Record<string, unknown>,
    env: NodeJS.ProcessEnv = ON,
    extra: Extra = {},
  ) => {
    const { client } = await connect(env, { isMailRunning: running, ...extra });
    const res = await client.callTool({ name: "apple_mail_watch", arguments: args });
    expect(res.isError).toBe(true);
    return (json(res) as { error: string }).error;
  };

  it("keeps the watch wording", async () => {
    expect(await refuse({})).toContain(
      "A watch needs a sender: give at least one entry in `from` or `domains`.",
    );
    expect(await refuse({ domains: ["example.com"], mailboxes: ["Junk"] })).toContain(
      '"Junk" is never watched: Sent, Drafts, Junk and Trash are excluded, so a watch on it ' +
        "could never fire.",
    );
    expect(
      await refuse({ domains: ["example.com"], mailboxes: ["Archive"] }, ON, {
        isMailRunning: closed,
        osascript: runner(() => false),
      }),
    ).toContain(
      "Mailbox names cannot be resolved until Mail is running: Mail is what says which " +
        "mailboxes an account has. Open Mail and try again, or watch without `mailboxes`.",
    );
    expect(
      await refuse({ domains: ["example.com"] }, { ...ON, APPLE_MAIL_INDEX_MODE: "immutable" }),
    ).toContain(
      "The Envelope Index only opened in immutable mode, which cannot see Mail's WAL, so the " +
        "newest mail is exactly what a watch would miss. Grant Full Disk Access so the index " +
        "opens read-only (or leave APPLE_MAIL_INDEX_MODE on auto), then try again.",
    );
    expect(
      await refuse(
        { domains: ["example.com"] },
        { ...ON, APPLE_MAIL_ENVELOPE_INDEX: join(dir, "missing", "Envelope Index") },
      ),
    ).toContain("The Envelope Index cannot be read, so there is nothing to watch: ");
  });
});

describe("apple_mail_unwatch", () => {
  it("removes a watch once, then reports false", async () => {
    const { client } = await connect(ON, { isMailRunning: running });
    const { watch } = json(
      await client.callTool({ name: "apple_mail_watch", arguments: { domains: ["a.com"] } }),
    );
    const first = json(await client.callTool({ name: "apple_mail_unwatch", arguments: { watch } }));
    const again = json(await client.callTool({ name: "apple_mail_unwatch", arguments: { watch } }));
    expect(first).toEqual({ removed: true });
    expect(again).toEqual({ removed: false });
  });
});

describe("a watch by mailbox name while Mail is closed", () => {
  const closedMail = () => {
    let up = false;
    const open = vi.fn(async () => (up = true));
    return { open, osascript: { ...runner(() => up), open }, isMailRunning: async () => up };
  };
  const watch = async (args: Record<string, unknown>, mail = closedMail()) => {
    const { client } = await connect(ON, mail);
    const r = await client.callTool({ name: "apple_mail_watch", arguments: args });
    return { r, open: mail.open };
  };

  it("opens Mail, resolves the name and says nothing about Mail being closed", async () => {
    const { r, open } = await watch({ from: ["sam@example.com"], mailboxes: ["INBOX"] });
    expect(r.isError, textOf(r)).toBeFalsy();
    expect(open).toHaveBeenCalledTimes(1);
    expect(json(r).filter.mailboxes).toEqual(["INBOX"]);
    expect(json(r).note).toBeUndefined();
  });

  it("opens nothing without mailbox names, and says Mail is closed", async () => {
    const { r, open } = await watch({ from: ["sam@example.com"] });
    expect(open).not.toHaveBeenCalled();
    expect(json(r).note).toMatch(/Mail is not running/);
  });

  it("refuses where opening is switched off", async () => {
    const { client } = await connect(ON, {
      osascript: { ...runner(() => false), open: async () => false },
      isMailRunning: closed,
    });
    const r = await client.callTool({
      name: "apple_mail_watch",
      arguments: { from: ["sam@example.com"], mailboxes: ["INBOX"] },
    });
    expect(r.isError).toBe(true);
    expect(textOf(r)).toMatch(/Open Mail and try again/);
  });
});

/** Each records whether the account read it sends could open Mail. */
describe("work that must never open Mail", () => {
  const recording = () => {
    const passive: boolean[] = [];
    const inner = runner();
    const osascript: OsascriptRunner = {
      run: ((script: string) => {
        passive.push(isPassive());
        return inner.run(script);
      }) as OsascriptRunner["run"],
    };
    return { passive, osascript };
  };
  const only = (passive: boolean[]) => {
    expect(passive.length).toBeGreaterThan(0);
    expect(passive).not.toContain(false);
  };

  it("locating the index, which every read from disk does", async () => {
    const { passive, osascript } = recording();
    await build({}, { osascript }).client.locate();
    only(passive);
  });

  it("a watch's refresh, first and forced", async () => {
    const { passive, osascript } = recording();
    const { watches } = build(ON, { osascript, isMailRunning: running });
    await watches!.ensure();
    await watches!.onTrigger(() => undefined);
    only(passive);
    watches!.close();
  });

  it("an event subscription by mailbox name, even with nothing cached", async () => {
    const passive: boolean[] = [];
    const osascript: OsascriptRunner = {
      run: (async () => {
        passive.push(isPassive());
        throw new MailNotRunningError(MAIL_SURFACE);
      }) as OsascriptRunner["run"],
    };
    // Mail answers pgrep once and is gone by the time it is asked anything.
    let asked = 0;
    const { events } = build(
      { APPLE_MAIL_ALLOW_EVENTS: "1" },
      { osascript, isMailRunning: async () => ++asked === 2 },
    );
    await mailEventAdapter(events!)
      .parseArguments({ from: ["sam@example.com"], mailboxes: ["INBOX"] })
      .catch(() => undefined);
    // Past the refusal for a closed Mail, and on to resolving the names.
    expect(asked).toBeGreaterThanOrEqual(2);
    expect(passive.length).toBeGreaterThan(1);
    only(passive);
    events!.close();
  });

  it("a watch on a mailbox that can never match, or with no index to read", async () => {
    const open = vi.fn(async () => true);
    const closedMail = { osascript: { ...runner(() => false), open }, isMailRunning: closed };
    const call = async (env: NodeJS.ProcessEnv, mailbox: string) => {
      const { client } = await connect({ ...ON, ...env }, closedMail);
      return client.callTool({
        name: "apple_mail_watch",
        arguments: { from: ["sam@example.com"], mailboxes: [mailbox] },
      });
    };
    expect(textOf(await call({}, "Sent Messages"))).toMatch(/never watched/);
    const noIndex = await call({ APPLE_MAIL_INDEX_MODE: "off" }, "INBOX");
    expect(textOf(noIndex)).toMatch(/cannot be read/);
    expect(open).not.toHaveBeenCalled();
  });
});
