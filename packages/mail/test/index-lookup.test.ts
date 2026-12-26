import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { DatabaseSync } from "node:sqlite";

import { afterAll, beforeAll, describe, expect, it, vi } from "vitest";

import { EnvelopeIndex } from "../src/client/envelope.js";
import { AppleMailClient } from "../src/client/mail.js";
import type { OsascriptRunner } from "../src/client/osascript.js";
import { decodeRef } from "../src/client/ref.js";
import { loadConfig } from "../src/config.js";

/**
 * Opening the index once, and resolving its mailboxes once per request.
 *
 * Synthetic throughout: a fixture index in a temp directory and a runner that
 * answers the account list like Mail. No Mail, no real store.
 */

const DDL = readFileSync(join(import.meta.dirname, "fixtures", "envelope-index.sql"), "utf8");

const ICLOUD = "98AC2C3D-408C-47E4-8FE4-6E64D1F58E99";
const GMAIL = "0F5CB1CC-7912-4AAE-90EA-4D28AD6DD98D";

const t = (iso: string) => Math.floor(Date.parse(iso) / 1000);

let dir: string;
let dbPath: string;

beforeAll(() => {
  dir = mkdtempSync(join(tmpdir(), "mail-index-lookup-"));
  dbPath = join(dir, "Envelope Index");
  const db = new DatabaseSync(dbPath);
  db.exec(DDL);
  db.exec(`
    INSERT INTO mailboxes (ROWID, url, total_count, unread_count) VALUES
      (1, 'imap://${ICLOUD}/INBOX', 0, 0),
      (2, 'imap://${ICLOUD}/Archive', 0, 0),
      (3, 'imap://${GMAIL}/INBOX', 0, 0);

    INSERT INTO subjects (ROWID, subject) VALUES (1, 'Alpha'), (2, 'Beta'), (3, 'Gamma');
    INSERT INTO addresses (ROWID, address, comment) VALUES (1, 'sam@example.com', 'Sam');

    INSERT INTO messages
      (ROWID, message_id, global_message_id, sender, subject_prefix, subject, date_sent,
       date_received, mailbox, flags, read, flagged, deleted, size, conversation_id)
    VALUES
      (201, 0, 1, 1, NULL, 1, ${t("2026-08-01T10:00:00Z")}, ${t("2026-08-01T10:00:05Z")}, 1, 0, 1, 0, 0, 100, 700),
      (202, 0, 2, 1, NULL, 2, ${t("2026-08-02T10:00:00Z")}, ${t("2026-08-02T10:00:05Z")}, 2, 0, 0, 0, 0, 100, 700),
      (203, 0, 3, 1, NULL, 3, ${t("2026-08-03T10:00:00Z")}, ${t("2026-08-03T10:00:05Z")}, 3, 0, 0, 1, 0, 100, 700);
  `);
  db.close();
});

afterAll(() => rmSync(dir, { recursive: true, force: true }));

const accounts = () => [
  {
    id: ICLOUD,
    name: "iCloud",
    enabled: true,
    accountType: "iCloud",
    emailAddresses: ["me@icloud.com"],
    fullName: "Me",
    directory: join(dir, "icloud"),
    messageCaching: "all messages and their attachments",
    // Junk is a mailbox Mail scripts but the index holds no row for.
    mailboxes: ["INBOX", "Archive", "Junk"],
  },
  {
    id: GMAIL,
    name: "Google",
    enabled: true,
    accountType: "imap",
    emailAddresses: ["me@gmail.com"],
    fullName: "Me",
    directory: join(dir, "gmail"),
    messageCaching: "all messages and their attachments",
    mailboxes: ["INBOX"],
  },
];

/**
 * A runner whose account list answers only when released, so a test can hold
 * the first `index()` inside `locate()` while a second caller arrives.
 */
const gatedRunner = () => {
  let release!: () => void;
  const gate = new Promise<void>((resolve) => {
    release = resolve;
  });
  const runner: OsascriptRunner = {
    run: vi.fn(async (script: string) => {
      if (script.includes("a.emailAddresses()")) {
        await gate;
        return accounts();
      }
      return [];
    }) as OsascriptRunner["run"],
  };
  return { runner, release };
};

const makeClient = (env: Record<string, string> = {}) => {
  const gated = gatedRunner();
  const config = loadConfig({ APPLE_MAIL_ENVELOPE_INDEX: dbPath, ...env });
  const client = new AppleMailClient({ config, osascript: gated.runner, ax: null });
  return { client, ...gated };
};

const ready = () => {
  const made = makeClient();
  made.release();
  return made;
};

describe("index(): concurrent first use", () => {
  it("gives every caller the same open index while the first is still locating it", async () => {
    const { client, release } = makeClient();
    const first = client.index();
    const second = client.index();
    // Both calls are in flight before locate() can answer.
    release();
    const [a, b] = await Promise.all([first, second]);
    expect(a).toBeInstanceOf(EnvelopeIndex);
    expect(b).toBe(a);
    expect(await client.index()).toBe(a);
    expect(client.indexError).toBeNull();
  });

  it("opens the database once however many callers race", async () => {
    const { client, release } = makeClient();
    const opened = vi.spyOn(client, "locate");
    const all = Array.from({ length: 5 }, () => client.index());
    release();
    const handles = await Promise.all(all);
    expect(new Set(handles).size).toBe(1);
    expect(handles[0]).not.toBeNull();
    expect(opened).toHaveBeenCalledTimes(1);
  });

  it("a racing read through the index answers from it rather than reporting none", async () => {
    const { client, release } = makeClient();
    const warm = client.index();
    const search = client.searchMessages({ limit: 10, offset: 0 });
    release();
    await warm;
    const result = await search;
    expect(result).not.toBeNull();
    expect(result?.messages.map((m) => m.subject).toSorted()).toEqual(["Alpha", "Beta", "Gamma"]);
  });

  it("shares a remembered failure the same way", async () => {
    const { client, release } = makeClient({ APPLE_MAIL_INDEX_MODE: "off" });
    release();
    const [a, b] = await Promise.all([client.index(), client.index()]);
    expect(a).toBeNull();
    expect(b).toBeNull();
    expect(client.indexError).toBe("APPLE_MAIL_INDEX_MODE=off");
  });

  it("remembers a failure to open rather than retrying it", async () => {
    const { client, release } = makeClient({
      APPLE_MAIL_ENVELOPE_INDEX: join(dir, "missing", "Envelope Index"),
    });
    release();
    const located = vi.spyOn(client, "locate");
    const [a, b] = await Promise.all([client.index(), client.index()]);
    expect(a).toBeNull();
    expect(b).toBeNull();
    expect(await client.index()).toBeNull();
    expect(located.mock.calls.length).toBeLessThanOrEqual(1);
  });
});

describe("one mailbox lookup per request", () => {
  it("searchMessages scoped to a mailbox resolves the index's mailboxes once", async () => {
    const { client } = ready();
    const lookup = vi.spyOn(client, "mailboxLookup");
    const result = await client.searchMessages({
      account: "iCloud",
      mailbox: "Archive",
      limit: 10,
      offset: 0,
    });
    expect(result?.messages.map((m) => m.subject)).toEqual(["Beta"]);
    expect(lookup).toHaveBeenCalledTimes(1);
  });

  it("listMessages reuses the lookup its scope already built", async () => {
    const { client } = ready();
    const account = (await client.accounts()).find((a) => a.id === ICLOUD);
    if (!account) throw new Error("fixture account missing");
    const lookup = vi.spyOn(client, "mailboxLookup");
    const listed = await client.listMessages(account, "INBOX", 10);
    expect(listed.source).toBe("index");
    expect(listed.messages.map((m) => m.subject)).toEqual(["Alpha"]);
    expect(lookup).toHaveBeenCalledTimes(1);
  });

  it("groupMessages by mailbox, scoped to an account, resolves once", async () => {
    const { client } = ready();
    const lookup = vi.spyOn(client, "mailboxLookup");
    const grouped = await client.groupMessages({ account: "iCloud", limit: 10 }, "mailbox");
    expect(grouped?.groups.map((g) => g.key).toSorted()).toEqual(["Archive", "INBOX"]);
    expect(grouped?.groups.every((g) => g.label === ICLOUD)).toBe(true);
    expect(lookup).toHaveBeenCalledTimes(1);
  });

  it("groupMessages over everything by sender reads no lookup at all", async () => {
    const { client } = ready();
    const lookup = vi.spyOn(client, "mailboxLookup");
    const grouped = await client.groupMessages({ limit: 10 }, "sender");
    expect(grouped?.groups[0]?.count).toBe(3);
    expect(lookup).not.toHaveBeenCalled();
  });

  it("mailboxRowidsFor resolves once for many names, and not at all for none", async () => {
    const { client } = ready();
    const lookup = vi.spyOn(client, "mailboxLookup");
    expect(await client.mailboxRowidsFor(["INBOX", "Archive"])).toEqual([1, 2, 3]);
    expect(lookup).toHaveBeenCalledTimes(1);
    expect(await client.mailboxRowidsFor([])).toEqual([]);
    expect(lookup).toHaveBeenCalledTimes(1);
  });

  it("a scope naming no indexed mailbox still refuses, naming what is indexed", async () => {
    const { client } = ready();
    await expect(
      client.searchMessages({ account: "iCloud", mailbox: "Junk", limit: 10, offset: 0 }),
    ).rejects.toThrow(/No mailbox matching "Junk".*Indexed there: Archive, INBOX\./);
  });
});

describe("summaries map each row to its own mailbox", () => {
  it("every search row carries the account and mailbox its URL names", async () => {
    const { client } = ready();
    const result = await client.searchMessages({ limit: 10, offset: 0 });
    const places = Object.fromEntries(
      (result?.messages ?? []).map((m) => {
        const ref = decodeRef(m.ref);
        return [m.subject, [ref.accountUuid, ref.mailbox, ref.id]];
      }),
    );
    expect(places).toEqual({
      Alpha: [ICLOUD, "INBOX", 201],
      Beta: [ICLOUD, "Archive", 202],
      Gamma: [GMAIL, "INBOX", 203],
    });
  });

  it("threadOf keeps the newest messages of a thread past the limit, and says how many there are", async () => {
    const { client } = ready();
    const ref = (await client.searchMessages({ subject: "Alpha", limit: 1, offset: 0 }))
      ?.messages[0]?.ref;
    if (!ref) throw new Error("fixture message missing");
    const whole = await client.threadOf(ref, 10);
    const cut = await client.threadOf(ref, 2);
    expect(cut?.total).toBe(3);
    expect(cut?.messages).toEqual(whole?.messages.slice(1));
  });

  it("threadOf maps a conversation spanning three mailboxes in one pass", async () => {
    const { client } = ready();
    const lookup = vi.spyOn(client, "mailboxLookup");
    const ref = (await client.searchMessages({ subject: "Alpha", limit: 1, offset: 0 }))
      ?.messages[0]?.ref;
    if (!ref) throw new Error("fixture message missing");
    lookup.mockClear();
    const thread = await client.threadOf(ref, 10);
    expect(thread?.total).toBe(3);
    expect(thread?.messages.map((m) => decodeRef(m.ref).mailbox).toSorted()).toEqual([
      "Archive",
      "INBOX",
      "INBOX",
    ]);
    expect(lookup).toHaveBeenCalledTimes(1);
  });
});
