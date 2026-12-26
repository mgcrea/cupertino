import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { DatabaseSync } from "node:sqlite";

import { afterAll, describe, expect, it, vi } from "vitest";

import { PreconditionError } from "../src/client/errors.js";
import { AppleMailClient } from "../src/client/mail.js";
import { MailboxMap, type MailAccount } from "../src/client/mailbox-map.js";
import type { OsascriptRunner } from "../src/client/osascript.js";
import { decodeRef, encodeRef } from "../src/client/ref.js";
import { loadConfig } from "../src/config.js";

/**
 * APPLE_MAIL_ACCOUNTS against refs.
 *
 * The allowlist filtered the account list, and every lane that resolves an
 * account by name went through that list. A message ref does not: it carries
 * its account's UUID, and the Apple Events fallbacks, the writes and threading
 * handed that UUID straight to Mail. A ref into an excluded account — from an
 * earlier unrestricted session, or written by hand — read, flagged, moved,
 * deleted and replied to that account's mail. Every ref is now checked before
 * anything is dispatched, and with no allowlist the check asks nothing at all.
 */

const WORK = "A1B2C3D4-0000-4000-8000-00000000000A";
const HOME = "B1B2C3D4-0000-4000-8000-00000000000B";
const GONE = "C1B2C3D4-0000-4000-8000-00000000000C";

const account = (id: string, name: string): MailAccount => ({
  id,
  name,
  enabled: true,
  accountType: "imap",
  emailAddresses: [`${name.toLowerCase()}@example.com`],
  fullName: null,
  directory: null,
  messageCaching: null,
  mailboxes: ["INBOX", "Archive", "Drafts"],
});

const ACCOUNTS = [account(WORK, "Work"), account(HOME, "Home")];

const isAccountRead = (script: string) => script.includes("a.emailAddresses()");

/** Answers the account list, and anything else with a shape every write accepts. */
const fakeRunner = () => {
  const run = vi.fn(async (script: string) => {
    if (isAccountRead(script)) return ACCOUNTS;
    return { mailbox: "INBOX", destination: "Archive", results: [], movedToTrash: true };
  });
  const runner = { run } as unknown as OsascriptRunner;
  const scripts = () => run.mock.calls.map(([script]) => script);
  return {
    runner,
    accountReads: () => scripts().filter(isAccountRead).length,
    dispatched: () => scripts().filter((s) => !isAccountRead(s)).length,
  };
};

const mailClient = (env: Record<string, string>, runner: OsascriptRunner) =>
  new AppleMailClient({
    config: loadConfig({ APPLE_MAIL_INDEX_MODE: "off", APPLE_MAIL_ALLOW_WRITES: "1", ...env }),
    osascript: runner,
    ax: null,
  });

const ref = (accountUuid: string, id = 42, mailbox = "INBOX") =>
  encodeRef({ accountUuid, mailbox, id });

/** Every ref-taking entry point, each called with the ref it is given. */
const ENTRY_POINTS: [string, (c: AppleMailClient, r: string) => Promise<unknown>][] = [
  ["getMessages", (c, r) => c.getMessages(decodeRef(r), [42])],
  ["getMessageBody", (c, r) => c.getMessageBody(r)],
  ["readMessageFile", (c, r) => c.readMessageFile(r)],
  ["getMessageSource", (c, r) => c.getMessageSource(r, { offset: 0, maxBytes: 1000 })],
  ["saveAttachment", (c, r) => c.saveAttachment(r, "a.pdf")],
  ["threadOf", (c, r) => c.threadOf(r, 10)],
  ["setFlags", (c, r) => c.setFlags([r], { read: true })],
  ["moveMessages", (c, r) => c.moveMessages([r], { destinationMailbox: "Archive" })],
  ["deleteMessages", (c, r) => c.deleteMessages([r])],
  ["updateDraft", (c, r) => c.updateDraft({ ref: r }, { body: "New text" })],
  ["replyOrForward", (c, r) => c.replyOrForward(r, { mode: "reply", sendNow: false })],
];

describe("a ref into an excluded account", () => {
  it.each(ENTRY_POINTS)("is refused by %s before Mail is asked anything", async (_, call) => {
    const mail = fakeRunner();
    const client = mailClient({ APPLE_MAIL_ACCOUNTS: "Work" }, mail.runner);

    const error = await call(client, ref(HOME)).catch((e: unknown) => e);

    expect(error).toBeInstanceOf(PreconditionError);
    expect((error as Error).message).toContain("APPLE_MAIL_ACCOUNTS");
    expect(mail.dispatched()).toBe(0);
  });

  it("refuses a whole batch that holds one, so no mailbox of it is changed", async () => {
    const mail = fakeRunner();
    const client = mailClient({ APPLE_MAIL_ACCOUNTS: "Work" }, mail.runner);

    for (const write of [
      () => client.setFlags([ref(WORK), ref(HOME, 7)], { flagged: true }),
      () => client.moveMessages([ref(WORK), ref(HOME, 7)], { destinationMailbox: "Archive" }),
      () => client.deleteMessages([ref(WORK), ref(HOME, 7)]),
    ]) {
      await expect(write()).rejects.toBeInstanceOf(PreconditionError);
    }
    expect(mail.dispatched()).toBe(0);
  });
});

describe("a ref into an admitted account", () => {
  it("dispatches, reading the account list once and then from its cache", async () => {
    const mail = fakeRunner();
    const client = mailClient({ APPLE_MAIL_ACCOUNTS: "work" }, mail.runner);

    await client.setFlags([ref(WORK)], { read: true });
    await client.deleteMessages([ref(WORK, 43)]);

    expect(mail.dispatched()).toBe(2);
    expect(mail.accountReads()).toBe(1);
  });

  it("asks for no account list when the allowlist names its UUID", async () => {
    const mail = fakeRunner();
    const client = mailClient({ APPLE_MAIL_ACCOUNTS: WORK }, mail.runner);

    await client.setFlags([ref(WORK)], { read: true });

    expect(mail.dispatched()).toBe(1);
    expect(mail.accountReads()).toBe(0);
  });
});

/**
 * The entry points that go straight to Apple Events. The file lane reads the
 * account list for the account's directory whatever the allowlist, and
 * threading with the index off asks Mail nothing, so neither measures the guard.
 */
const APPLE_EVENTS_ONLY = new Set([
  "getMessages",
  "setFlags",
  "moveMessages",
  "deleteMessages",
  "updateDraft",
  "replyOrForward",
]);

describe("with no allowlist", () => {
  it.each(ENTRY_POINTS.filter(([name]) => APPLE_EVENTS_ONLY.has(name)))(
    "%s dispatches without reading the account list",
    async (name, call) => {
      const mail = fakeRunner();
      const client = mailClient({}, mail.runner);

      // Some of these fail on the fake's canned answer after dispatching; what
      // is measured is that nothing stood between the call and Mail.
      await call(client, ref(HOME)).catch(() => undefined);

      expect(mail.dispatched(), name).toBeGreaterThan(0);
      expect(mail.accountReads(), name).toBe(0);
    },
  );
});

describe("MailboxMap.assertAdmitted", () => {
  const map = (allowlist: string[]) => {
    const mail = fakeRunner();
    return { mail, map: new MailboxMap({ runner: mail.runner, allowlist, ttlMs: 60_000 }) };
  };

  it("refuses an account the last read excluded without reading again", async () => {
    const { mail, map: m } = map(["Work"]);
    await m.accounts();

    await expect(m.assertAdmitted([HOME])).rejects.toBeInstanceOf(PreconditionError);
    expect(mail.accountReads()).toBe(1);
  });

  it("gives a UUID no read has seen one fresh read before refusing it", async () => {
    const { mail, map: m } = map(["Work"]);
    await m.accounts();

    await expect(m.assertAdmitted([GONE])).rejects.toThrow(GONE);
    expect(mail.accountReads()).toBe(2);
  });

  it("admits every account, and reads nothing, with no allowlist", async () => {
    const { mail, map: m } = map([]);

    await m.assertAdmitted([HOME, GONE]);
    expect(mail.accountReads()).toBe(0);
  });
});

describe("threading with an allowlist", () => {
  const dir = mkdtempSync(join(tmpdir(), "account-guard-"));
  const dbPath = join(dir, "Envelope Index");
  const db = new DatabaseSync(dbPath);
  db.exec(readFileSync(join(import.meta.dirname, "fixtures", "envelope-index.sql"), "utf8"));
  // One conversation across both accounts: row 10 in Work, row 20 in Home.
  db.exec(`
    INSERT INTO mailboxes (ROWID, url, total_count, unread_count) VALUES
      (1, 'imap://${WORK}/INBOX', 1, 0),
      (2, 'imap://${HOME}/INBOX', 1, 0);
    INSERT INTO subjects (ROWID, subject) VALUES (1, 'Shared thread');
    INSERT INTO addresses (ROWID, address, comment) VALUES (1, 'sender@example.com', 'Sender');
    INSERT INTO messages
      (ROWID, message_id, global_message_id, sender, subject_prefix, subject, date_sent,
       date_received, mailbox, flags, read, flagged, deleted, size, conversation_id)
    VALUES
      (10, 0, 1, 1, NULL, 1, 1786000000, 1786000005, 1, 0, 1, 0, 0, 900, 7),
      (20, 0, 2, 1, NULL, 1, 1786000100, 1786000105, 2, 0, 1, 0, 0, 900, 7);
  `);
  db.close();
  afterAll(() => rmSync(dir, { recursive: true, force: true }));

  const client = () =>
    mailClient(
      {
        APPLE_MAIL_ACCOUNTS: "Work",
        APPLE_MAIL_INDEX_MODE: "ro",
        APPLE_MAIL_ENVELOPE_INDEX: dbPath,
      },
      fakeRunner().runner,
    );

  it("refuses an admitted account's ref whose row id is an excluded account's message", async () => {
    await expect(client().threadOf(ref(WORK, 20), 10)).rejects.toThrow("APPLE_MAIL_ACCOUNTS");
  });

  it("returns only the admitted account's messages of a thread", async () => {
    const thread = await client().threadOf(ref(WORK, 10), 10);
    expect(thread?.messages.map((m) => m.ref)).toEqual([ref(WORK, 10)]);
    expect(thread?.total).toBe(1);
  });
});
