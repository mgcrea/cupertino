import {
  closeSync,
  existsSync,
  lstatSync,
  mkdirSync,
  mkdtempSync,
  openSync,
  readdirSync,
  readFileSync,
  readSync,
  rmSync,
  statSync,
} from "node:fs";
import { basename, extname, isAbsolute, join, resolve as resolvePath } from "node:path";

import {
  createAppOpener,
  passively,
  settleGroups,
  writeConfinedFile,
} from "@mgcrea/mcp-apple-core";

import type { Config } from "../config.js";
import { MailAxLane } from "./ax.js";
import { scanBodies } from "./body-scan.js";
import { composeNatively } from "./compose.js";
import {
  createEmlxLookupCache,
  extractAttachment,
  lookupEmlx,
  pageUtf8,
  readEmlx,
  readEmlxSource,
  type EmlxLookup,
  type ParsedMessage,
  type SourcePage,
} from "./emlx.js";
import {
  EnvelopeIndex,
  openIndex,
  type GroupField,
  type GroupResult,
  type MessageRow,
  type SearchFilters,
} from "./envelope.js";
import {
  AttachmentNotStoredError,
  MAIL_SURFACE,
  MailNotRunningError,
  MessageNotFoundError,
  OsascriptTimeoutError,
  PreconditionError,
  ProtocolError,
} from "./errors.js";
import { COUNT_MAILBOX, GET_MESSAGES, LIST_MAILBOXES, LIST_RECENT } from "./jxa/read.js";
import {
  COMPOSER_ACCESS,
  CHECK_FOR_NEW_MAIL,
  CREATE_MAILBOX,
  DELETE_MESSAGES,
  DRAFT_FACTS,
  FETCH_ATTACHMENT,
  MOVE_MESSAGES,
  REPLY_OR_FORWARD,
  SEND_MESSAGE,
  SET_FLAGS,
  UPDATE_DRAFT,
} from "./jxa/write.js";
import { locateEnvelopeIndex, type LocateResult } from "./locate.js";
import { MailboxMap, type MailAccount } from "./mailbox-map.js";
import { decodeEncodedWords } from "./mime.js";
import {
  createOsascriptRunner,
  type Logger,
  type OsascriptRunner,
  withBusyRetry,
} from "./osascript.js";
import { pickOriginal, rebuildDraft, type OriginalLookup } from "./rebuild.js";
import { decodeRef, encodeRef, groupRefsByMailbox, type MessageRef } from "./ref.js";
import { reviseDraftInPlace, type DraftFacts } from "./revise.js";

/**
 * How long the process may take to have Mail download one attachment. A large
 * Gmail PDF can outlast the ordinary 30 s budget. Mail's own reply deadline is
 * the default Apple Event timeout, 120 s from when `save` is sent; the margin
 * lets the script's catch around `save` answer first, with Mail's reason,
 * rather than the process being killed with none.
 */
const FETCH_TIMEOUT_MS = 135_000;

/** What FETCH_ATTACHMENT answers. */
type FetchAnswer =
  | { saved: true; downloaded: boolean | null; fileSize: number | null }
  | { saved: false; reason: "none"; names: string[] }
  | { saved: false; reason: "ambiguous"; count: number }
  | { saved: false; reason: "save-failed"; downloaded: boolean | null; error: string };

const isFetchAnswer = (value: unknown): value is FetchAnswer => {
  if (typeof value !== "object" || value === null || !("saved" in value)) return false;
  const a = value as Record<string, unknown>;
  if (a.saved === true) return true;
  if (a.reason === "none") return Array.isArray(a.names);
  if (a.reason === "ambiguous") return typeof a.count === "number";
  return a.reason === "save-failed" && typeof a.error === "string";
};

/**
 * The facade every tool talks to. It owns three things the tools should not
 * each re-decide: which lane answers a question, what to say when a lane is
 * unavailable, and the read-after-write rule.
 */

/**
 * The three fields `ref` is built from.
 *
 * Kept off `MessageSummary` deliberately. `ref` is `encodeRef` over exactly
 * these, so emitting them beside it repeats the same identity three more times
 * on every row of every list - measured at 38% of a 25-row reply for something
 * that round-trips through `decodeRef`. Both lanes carry them internally and
 * drop them once the ref exists.
 */
export type MessageIdentity = {
  id: number;
  accountUuid: string;
  mailbox: string;
};

export type MessageSummary = {
  ref: string;
  subject: string | null;
  sender: string | null;
  dateReceived: string | null;
  dateSent?: string | null;
  messageId?: string | null;
  read: boolean | null;
  flagged?: boolean | null;
  junk?: boolean | null;
  size?: number | null;
  content?: string | null;
  source?: string | null;
  allHeaders?: string | null;
};

export type LaneStatus = {
  applescript: "live" | "unavailable";
  index: "live" | "unavailable" | "disabled";
  indexReason: string | null;
  indexMode?: string;
  schemaFingerprint?: string;
};

/**
 * What a body search actually did, reported alongside the results.
 *
 * The bound is declared rather than hidden. A scan that silently stopped at the
 * newest N messages would answer "not found" for older mail indistinguishably
 * from a real absence, and the model has no way to tell the two apart — so when
 * the candidate set is too wide this says so, with both numbers, and returns
 * nothing rather than a partial answer dressed as a complete one.
 */
export type BodyScanReport =
  | {
      status: "ok";
      candidates: number;
      scanned: number;
      matched: number;
      /** Candidates with no readable message file. Usually a missing grant. */
      unreadable: number;
      elapsedMs: number;
      bound: number;
    }
  | { status: "over-bound"; candidates: number; bound: number };

/** What `#lookupMessageFile` found, and — when it found nothing — why. */
type MessageFileLookup =
  | { found: true; path: string; partial: boolean }
  | { found: false; lookup?: Extract<EmlxLookup, { found: false }>; explain: string };

/** The FDA sentence, kept verbatim for the case where FDA really is the problem. */
/**
 * A display name, quoted when it holds a comma, and only then.
 *
 * The index keeps the name bare, and an Exchange "Last, First" unquoted reads
 * as two recipients: that is the case this exists for. Mail's own `sender`
 * cannot be matched exactly by any rule on the name, because it echoes the
 * From header as the sending client wrote it — measured, a name with a period
 * came back quoted from one sender and bare from others, which RFC 5322's
 * obsolete phrase syntax allows. A comma is where the two forms stop meaning
 * the same thing, and every one of the 361 comma names measured was quoted.
 */
const displayName = (name: string): string =>
  name.includes(",") ? `"${name.replaceAll(/["\\]/g, "\\$&")}"` : name;

/** One index mailbox row resolved to the account and mailbox name Mail scripts. */
type MailboxEntry = { accountUuid: string; mailbox: string; url: string };

/** One mailbox of one account, as a single map key. */
const mailboxKey = (accountUuid: string, name: string): string => `${accountUuid}\u0000${name}`;

const FDA_HINT =
  "The message file could not be read. Grant Full Disk Access to the app running this server " +
  "and restart it.";

/** The refs a mailbox group was given, for the rows of a group whose script threw. */
const refsOfGroup = (group: MessageRef[]): string[] => group.map((r) => encodeRef(r));

export type AppleMailClientOptions = {
  config: Config;
  logger?: Logger | undefined;
  osascript?: OsascriptRunner | undefined;
  /**
   * The composer lane, for tests.
   *
   * A seam of the same shape as `osascript`: passing null pins the System Events
   * path on a machine that IS hosted, and passing a stub drives the native one
   * on a machine that is not. Undefined means "ask the environment", which is
   * what the server does.
   */
  ax?: MailAxLane | null | undefined;
};

/** What a call that needs the app's composer verb answers when the app is not hosting this server. */
const nativeOnlyRefusal = (what: string): Record<string, unknown> => ({
  replaced: false,
  degraded: true,
  method: "inPlace",
  capability: "composer",
  reason:
    `${what} needs Cupertino's native composer, and this server was not started by Cupertino. ` +
    "Nothing was changed.",
  hint:
    "Run the Mail server from Cupertino.app, or pass a ref and a whole body to rewrite the " +
    "draft the older way.",
});

/** A verified native edit ends the session it opened: see `MailAxLane.release`. */
const released = async (
  lane: MailAxLane,
  result: Record<string, unknown>,
): Promise<Record<string, unknown>> => {
  if (result.replaced === true) await lane.release();
  return result;
};

export class AppleMailClient {
  readonly config: Config;
  readonly runner: OsascriptRunner;
  readonly mailboxes: MailboxMap;
  readonly #logger: Logger | undefined;

  /**
   * The native Accessibility lane, when this server is hosted by Cupertino.
   *
   * Null when it is not — a package installed from npm and run by hand — and
   * that is the supported case rather than a fault, so every use of it falls
   * back to the System Events path rather than refusing. `diagnostics` reports
   * which one is live.
   */
  readonly #ax: MailAxLane | null;

  #located: LocateResult | null = null;
  #indexError: string | null = null;
  /** The composer handles this server has given out, for `#editComposerDirectly`. */
  readonly #given = new Set<string>();
  /**
   * The one attempt at opening the index, shared by every caller. A boolean
   * set before the first `await` let a second caller arriving while `locate()`
   * was still asking Mail read the not-yet-set handle and answer "no index".
   */
  #indexOpening: Promise<EnvelopeIndex | null> | null = null;

  constructor(opts: AppleMailClientOptions) {
    this.config = opts.config;
    this.#logger = opts.logger;
    this.runner =
      opts.osascript ??
      createOsascriptRunner({
        osascriptPath: opts.config.osascriptPath,
        timeoutMs: opts.config.osascriptTimeoutMs,
        surface: MAIL_SURFACE,
        logger: opts.logger,
        openApp: opts.config.openApp
          ? createAppOpener({
              bundleId: "com.apple.mail",
              surface: MAIL_SURFACE,
              osascriptPath: opts.config.osascriptPath,
              logger: opts.logger,
            })
          : undefined,
      });
    this.mailboxes = new MailboxMap({
      runner: this.runner,
      allowlist: opts.config.accounts,
      ttlMs: opts.config.mailboxCacheTtlMs,
    });
    this.#ax =
      opts.ax !== undefined
        ? opts.ax
        : MailAxLane.open(process.env, { handBack: opts.config.handBackAfterDraft });
  }

  /** Which composer lane is live, for `diagnostics` to report. */
  get composerLane(): "accessibility" | "system-events" {
    return this.#ax ? "accessibility" : "system-events";
  }

  accounts(force = false): Promise<MailAccount[]> {
    return this.mailboxes.accounts(force);
  }

  /**
   * Where the Envelope Index is and whether we may read it. Resolved lazily and
   * cached: it needs an Apple Event to ask Mail for its own directory, and that
   * answer does not change while the process lives.
   */
  async locate(force = false): Promise<LocateResult> {
    if (this.#located && !force) return this.#located;

    let accountDirectory: string | undefined;
    try {
      // Only refines a location that is found without it, and every index read
      // comes through here, so it is not worth opening Mail for.
      const accounts = await passively(() => this.accounts());
      accountDirectory = accounts.find((a) => a.directory)?.directory ?? undefined;
    } catch (err) {
      this.#logger?.debug?.("locate: could not ask Mail for its account directory", err);
    }

    this.#located = locateEnvelopeIndex({
      envelopeIndexPath: this.config.envelopeIndexPath,
      mailRoot: this.config.mailRoot,
      accountDirectory,
    });
    return this.#located;
  }

  /**
   * Whether the composer can be reached, and which grant is missing if not.
   *
   * Reported by diagnostics rather than only discovered on a failed reply.
   * Automation-to-Mail and Full Disk Access being granted says nothing about
   * either of these, and every read tool works without them — so the only
   * signal used to be a `COMPOSER_NOT_FOUND` on a window that was
   * demonstrably on screen, with no way to tell which permission was at fault.
   *
   * Never throws. A probe that cannot answer must not be the reason
   * diagnostics fails, and "unknown" is an honest third state.
   */
  async composerAccess(): Promise<{
    accessibility: "granted" | "denied" | "unknown";
    systemEvents: "granted" | "denied" | "notDetermined" | "error" | "unknown";
    /**
     * Whether Mail's UI could actually be read, which is the only one of these
     * three that is evidence rather than a claim. The flag above answers for an
     * identity, and an identity can be ambiguous: one bundle id was measured
     * holding four Accessibility entries at once, with the app's own check and
     * its servers' checks matching different ones. `inconclusive` is Mail with
     * no windows open, where nothing can be concluded either way.
     */
    uiRead: "granted" | "denied" | "inconclusive" | "unknown";
    windows: (string | null)[] | null;
  }> {
    try {
      return await this.runner.run(COMPOSER_ACCESS);
    } catch {
      return {
        accessibility: "unknown",
        systemEvents: "unknown",
        uiRead: "unknown",
        windows: null,
      };
    }
  }

  /**
   * Can the NATIVE lane actually read Mail's windows, right now?
   *
   * The same principle `composerAccess` states for the System Events path, for
   * the same reason: `composerLane` above says which lane is configured, and
   * configured is a claim. This is the functional read, and when the two
   * disagree this is the one to believe.
   *
   * Null when there is no native lane, which is not a failure — see `#ax`.
   */
  async composerAxReach(): Promise<{
    ok: boolean;
    refusal: string | null;
    windows: string[] | null;
  } | null> {
    if (!this.#ax) return null;
    const reach = await this.#ax.reach();
    return { ok: reach.ok, refusal: reach.refusal, windows: reach.windows };
  }

  async lanes(): Promise<LaneStatus> {
    /**
     * Probe twice before declaring the lane dead.
     *
     * The FIRST Apple Event a fresh process sends is what triggers the macOS
     * Automation prompt, and osascript can come back failed while the user is
     * still deciding. Reporting "denied" off that one attempt produced a
     * diagnostic that said automation was denied in the same breath as listing
     * four accounts it had just read over automation — which sends people to
     * fix a permission that was never the problem.
     */
    let applescript: LaneStatus["applescript"] = "unavailable";
    for (let attempt = 0; attempt < 2; attempt += 1) {
      try {
        await this.accounts();
        applescript = "live";
        break;
      } catch {
        if (attempt === 0) await new Promise((r) => setTimeout(r, 400));
      }
    }

    if (this.config.indexMode === "off") {
      return { applescript, index: "disabled", indexReason: "APPLE_MAIL_INDEX_MODE=off" };
    }
    const index = await this.index();
    return {
      applescript,
      index: index ? "live" : "unavailable",
      indexReason: index ? null : (this.#indexError ?? (await this.locate()).reason),
      ...(index ? { indexMode: index.mode, schemaFingerprint: index.caps.fingerprint } : {}),
    };
  }

  /**
   * Mailbox names, and counts when asked for.
   *
   * Names come from the account list, which already carries every mailbox name
   * Mail scripts (LIST_ACCOUNTS reads the same `a.mailboxes()` LIST_MAILBOXES
   * did), so listing them sends no Apple Event of its own. Counts come from the
   * index in one pass when it is live — the same count `count_messages` gives,
   * Gmail labels included — and from Mail otherwise, which measured 1.2 s for
   * every mailbox on a live machine.
   */
  async listMailboxes(opts: { accountUuids?: string[]; withCounts: boolean }): Promise<
    {
      accountUuid: string;
      accountName: string;
      name: string;
      unread?: number | null;
      total?: number | null;
      countsSource?: "index";
    }[]
  > {
    const accounts = await this.accounts();
    const allowed = opts.accountUuids?.length
      ? accounts.filter((a) => opts.accountUuids?.includes(a.id))
      : accounts;
    // LIST_MAILBOXES reads an empty list as "every account", which is the
    // opposite of what an allowlist admitting none of them means.
    if (!allowed.length) return [];

    const names = allowed.flatMap((a) =>
      a.mailboxes.map((name) => ({ accountUuid: a.id, accountName: a.name, name })),
    );
    if (!opts.withCounts) return names;

    const index = await this.index();
    if (!index) {
      return withBusyRetry(() =>
        this.runner.run(LIST_MAILBOXES, {
          accountUuids: allowed.map((a) => a.id),
          withCounts: true,
        }),
      );
    }

    const lookup = await this.mailboxLookup();
    const groups = names.map((m) => ({
      key: mailboxKey(m.accountUuid, m.name),
      rowids: this.#indexRowids(lookup, m.accountUuid, m.name),
    }));
    const counts = index.countGroups(groups);
    return names.map((m, i) => {
      // No index row at all is "not known", not zero. A mailbox the index does
      // hold but which has no messages is a real zero, and countGroups reports
      // nothing for it because nothing matched.
      const held = (groups[i]?.rowids.length ?? 0) > 0;
      const c = counts.get(mailboxKey(m.accountUuid, m.name));
      return {
        ...m,
        total: held ? (c?.total ?? 0) : null,
        unread: held ? (c?.unread ?? 0) : null,
        countsSource: "index" as const,
      };
    });
  }

  /**
   * Index rowids for one account's mailbox name, matched exactly as
   * `#targetMailboxRowids` matches them, so a count reached either way agrees.
   */
  #indexRowids(
    lookup: Map<number, { accountUuid: string; mailbox: string; url: string }>,
    accountUuid: string,
    name: string,
  ): number[] {
    const wanted = name.toLowerCase();
    const rowids: number[] = [];
    for (const [rowid, entry] of lookup) {
      if (entry.accountUuid === accountUuid && entry.mailbox.toLowerCase() === wanted) {
        rowids.push(rowid);
      }
    }
    return rowids;
  }

  /**
   * Why the index cannot answer for one mailbox, or its rowids when it can.
   * Either way the caller still has Apple Events to fall back on.
   */
  async #indexScope(
    account: MailAccount,
    name: string,
  ): Promise<
    | { index: EnvelopeIndex; rowids: number[]; lookup: Map<number, MailboxEntry> }
    | { reason: string }
  > {
    const index = await this.index();
    if (!index)
      return { reason: `The search index is unavailable: ${this.#indexError ?? "unknown"}` };
    const lookup = await this.mailboxLookup();
    const rowids = this.#indexRowids(lookup, account.id, name);
    if (rowids.length === 0) {
      return { reason: `Mail's search index holds no mailbox "${name}" for "${account.name}".` };
    }
    return { index, rowids, lookup };
  }

  /**
   * The newest messages in one mailbox: from the index when it holds the
   * mailbox, which takes milliseconds and is held only to `limit`; over Apple
   * Events otherwise, which measured 8.4 s for twenty and is capped.
   */
  async listMessages(
    account: MailAccount,
    mailbox: string,
    limit: number,
  ): Promise<
    { mailbox: string; total: number; messages: MessageSummary[] } & (
      | { source: "index" }
      | { source: "applescript"; fallbackReason: string }
    )
  > {
    const name = await this.mailboxes.resolveMailbox(account, mailbox);
    const scope = await this.#indexScope(account, name);
    if ("reason" in scope) {
      const recent = await this.listRecent(account, name, limit);
      return { ...recent, source: "applescript", fallbackReason: scope.reason };
    }
    const byUrl = this.#byUrl(scope.lookup);
    // Each ref names the mailbox listed, as the Apple Events lane's did, not
    // the one the row lives in: a Gmail INBOX holds its messages by label, and
    // a move or delete by an All Mail ref would act on All Mail. The message's
    // file is still found where the row lives (`#lookupMessageFile`).
    const messages = scope.index
      .search({ mailboxRowids: scope.rowids, limit, offset: 0 })
      .map((r) => {
        const summary = this.#rowToSummary(r, byUrl);
        return summary
          ? { ...summary, ref: encodeRef({ accountUuid: account.id, mailbox: name, id: r.rowid }) }
          : null;
      })
      .filter((m): m is MessageSummary => m !== null);
    const { total } = scope.index.count({ mailboxRowids: scope.rowids });
    return { mailbox: name, total, messages, source: "index" };
  }

  /**
   * Total and unread for one mailbox. The index answers alone when it holds
   * the mailbox; Mail's own figure is asked for only when it cannot, since
   * that figure is the cached badge value and the Apple Event cost 0.77 s.
   */
  async countMessages(
    account: MailAccount,
    mailbox: string,
  ): Promise<
    | { mailbox: string; total: number; unread: { index: number }; source: "index" }
    | {
        mailbox: string;
        total: number | null;
        unread: { applescript: number | null; index: null };
        source: "applescript";
        fallbackReason: string;
      }
  > {
    const name = await this.mailboxes.resolveMailbox(account, mailbox);
    const scope = await this.#indexScope(account, name);
    if ("reason" in scope) {
      const counts = await this.countMailbox(account, name);
      return {
        mailbox: counts.mailbox,
        total: counts.total,
        unread: { applescript: counts.unread, index: null },
        source: "applescript",
        fallbackReason: scope.reason,
      };
    }
    const { total, unread } = scope.index.count({ mailboxRowids: scope.rowids });
    return { mailbox: name, total, unread: { index: unread }, source: "index" };
  }

  async countMailbox(account: MailAccount, mailbox: string) {
    const name = this.mailboxes.resolveMailboxName(account, mailbox);
    return withBusyRetry(() =>
      this.runner.run<{
        accountUuid: string;
        mailbox: string;
        total: number | null;
        unread: number | null;
      }>(COUNT_MAILBOX, { accountUuid: account.id, mailbox: name }),
    );
  }

  /**
   * The degraded listing lane. Capped rather than paginated on purpose: each
   * extra message costs another ~42ms per property, so a "just fetch 500" call
   * is a 20-second call, and a limit the model can see beats a timeout it cannot.
   */
  async listRecent(
    account: MailAccount,
    mailbox: string,
    limit: number,
  ): Promise<{ mailbox: string; total: number; messages: MessageSummary[] }> {
    const name = this.mailboxes.resolveMailboxName(account, mailbox);
    const capped = Math.min(limit, this.config.degradedMaxMessages);
    const raw = await withBusyRetry(() =>
      this.runner.run<{
        mailbox: string;
        total: number;
        messages: (Omit<MessageSummary, "ref"> & MessageIdentity)[];
      }>(LIST_RECENT, { accountUuid: account.id, mailbox: name, limit: capped }),
    );
    return { ...raw, messages: raw.messages.map((m) => this.#withRef(m)) };
  }

  /**
   * Refuse refs into accounts APPLE_MAIL_ACCOUNTS excludes, before any lane is
   * asked anything. Every ref-taking method calls this first: the lanes address
   * Mail by the ref's account UUID, which the filtered account list never sees.
   * With no allowlist it returns at once, with no account read.
   */
  async #admitRefs(refs: Iterable<{ accountUuid: string }>): Promise<void> {
    if (!this.mailboxes.restricted) return;
    await this.mailboxes.assertAdmitted([...refs].map((r) => r.accountUuid));
  }

  /** Resolve message ids inside one mailbox. This is the search-to-action bridge. */
  async getMessages(
    ref: { accountUuid: string; mailbox: string },
    ids: number[],
    opts: { withContent?: boolean; withSource?: boolean; withHeaders?: boolean } = {},
  ): Promise<MessageSummary[]> {
    await this.#admitRefs([ref]);
    const raw = await withBusyRetry(() =>
      this.runner.run<(Omit<MessageSummary, "ref"> & MessageIdentity & { found?: boolean })[]>(
        GET_MESSAGES,
        {
          accountUuid: ref.accountUuid,
          mailbox: ref.mailbox,
          ids,
          withContent: opts.withContent ?? false,
          withSource: opts.withSource ?? false,
          withHeaders: opts.withHeaders ?? false,
        },
      ),
    );
    return raw.filter((m) => m.found !== false).map((m) => this.#withRef(m));
  }

  // ── index lane ─────────────────────────────────────────────────────────────

  /**
   * Open the index on first use, once. A failure is remembered rather than
   * retried on every call: the usual cause is a missing permission, which will
   * not change until the user restarts the host app anyway.
   */
  index(): Promise<EnvelopeIndex | null> {
    this.#indexOpening ??= this.#openIndex();
    return this.#indexOpening;
  }

  async #openIndex(): Promise<EnvelopeIndex | null> {
    if (this.config.indexMode === "off") {
      this.#indexError = "APPLE_MAIL_INDEX_MODE=off";
      return null;
    }
    try {
      const located = await this.locate();
      if (!located.envelopeIndexPath) {
        this.#indexError = located.reason;
        return null;
      }
      return new EnvelopeIndex(
        openIndex(located.envelopeIndexPath, this.config.indexMode, this.#logger),
      );
    } catch (err) {
      this.#indexError = err instanceof Error ? err.message : String(err);
      return null;
    }
  }

  get indexError(): string | null {
    return this.#indexError;
  }

  /** How stale the index file is, so callers can see when they are reading history. */
  async indexAgeSeconds(): Promise<number | null> {
    const located = await this.locate();
    if (!located.mtime) return null;
    return Math.max(0, Math.round((Date.now() - Date.parse(located.mtime)) / 1000));
  }

  /**
   * Map index mailbox rows onto scriptable account/mailbox names.
   *
   * Three of the mailbox URLs on a real machine are `local://` (On My Mac) with
   * no account UUID in the host position, so entries that do not resolve are
   * dropped rather than guessed at.
   */
  async mailboxLookup(): Promise<Map<number, MailboxEntry>> {
    const index = await this.index();
    const map = new Map<number, MailboxEntry>();
    if (!index) return map;
    const accounts = await this.mailboxes.accounts();
    for (const row of index.mailboxes()) {
      const resolved = this.mailboxes.resolveIndexUrlIn(accounts, row.url);
      if (!resolved) continue;
      map.set(row.rowid, {
        accountUuid: resolved.account.id,
        mailbox: resolved.mailbox,
        url: row.url,
      });
    }
    return map;
  }

  /**
   * The same entries keyed by mailbox URL, which is what a message row names.
   * Built once per request from that request's lookup, so turning N rows into
   * summaries costs N map reads rather than N scans of every mailbox. The
   * first entry for a URL wins, as the scan it replaces found it first.
   */
  #byUrl(lookup: Map<number, MailboxEntry>): Map<string, MailboxEntry> {
    const byUrl = new Map<string, MailboxEntry>();
    for (const entry of lookup.values()) if (!byUrl.has(entry.url)) byUrl.set(entry.url, entry);
    return byUrl;
  }

  /**
   * Index rowids for mailbox names, each resolved exactly as `searchMessages`
   * resolves its `mailbox` filter (same lookup, same refusal naming an unknown
   * one), then united. A watch scopes itself with this so "Archive" means the
   * same mailboxes in both places.
   */
  async mailboxRowidsFor(names: string[]): Promise<number[]> {
    const rowids = new Set<number>();
    if (!names.length) return [];
    const lookup = await this.mailboxLookup();
    for (const mailbox of names) {
      for (const id of (await this.#targetMailboxRowids({ mailbox }, lookup)) ?? []) rowids.add(id);
    }
    return [...rowids].toSorted((a, b) => a - b);
  }

  /**
   * Resolve account/mailbox filters down to the index rowids they cover.
   * `given` is the caller's mailbox lookup, when it already built one for this
   * request, so the index's mailbox table is not read and resolved twice.
   */
  async #targetMailboxRowids(
    opts: {
      account?: string | undefined;
      mailbox?: string | undefined;
    },
    given?: Map<number, MailboxEntry>,
  ): Promise<number[] | undefined> {
    if (!opts.account && !opts.mailbox) {
      if (!this.mailboxes.restricted) return undefined;
      // With an allowlist, "no scope" means the admitted accounts, in SQL.
      // Returning undefined here made the predicate `1=1`: groupBy counted and
      // named senders from excluded accounts, and search applied LIMIT/OFFSET
      // before `#rowToSummary` dropped their rows, so pages came back short or
      // empty. That drop stays as a second line of defence. An allowlist that
      // admits no indexed mailbox scopes to `[]`, which narrows to nothing.
      const index = await this.index();
      const rowids: number[] = [];
      for (const row of index?.mailboxes() ?? []) {
        if (await this.mailboxes.admitsIndexUrl(row.url)) rowids.push(row.rowid);
      }
      return rowids;
    }
    const lookup = given ?? (await this.mailboxLookup());
    const account = opts.account ? await this.mailboxes.resolveAccount(opts.account) : null;
    const wanted = opts.mailbox
      ? account
        ? await this.mailboxes.resolveMailbox(account, opts.mailbox)
        : opts.mailbox
      : null;

    const rowids: number[] = [];
    for (const [rowid, entry] of lookup) {
      if (account && entry.accountUuid !== account.id) continue;
      if (wanted && entry.mailbox.toLowerCase() !== wanted.toLowerCase()) continue;
      rowids.push(rowid);
    }

    // An empty result is a REFUSAL, never a filter that quietly disappears.
    //
    // `#mailboxPredicate` used to read `[]` the same way it reads `undefined`,
    // so a scope that matched no index rowid widened the query to the whole
    // archive: a search of one mailbox returned other accounts' mail, and
    // count_messages reported the archive total for a single mailbox. The
    // trigger is ordinary — a `local://` mailbox the URL ladder could not
    // resolve, or an account whose rows have not been indexed yet.
    if (rowids.length === 0) {
      const known = [...lookup.values()]
        .filter((e) => !account || e.accountUuid === account.id)
        .map((e) => e.mailbox);
      const unique = [...new Set(known)].toSorted();
      throw new PreconditionError(
        `No mailbox matching ${JSON.stringify(opts.mailbox ?? "")}` +
          `${account ? ` in account ${JSON.stringify(account.name)}` : ""} is present in ` +
          `Mail's search index.` +
          (unique.length
            ? ` Indexed there: ${unique.slice(0, 20).join(", ")}.`
            : " That account has no indexed mailboxes at all."),
      );
    }
    return rowids;
  }

  /**
   * Aggregate matches instead of listing them.
   *
   * Same filters as `searchMessages`, same index — the difference is that the
   * counting happens in SQLite over the whole match set rather than in the
   * model's head over a page of it. Returns null on the same condition
   * `searchMessages` does, so callers keep one degradation path.
   */
  async groupMessages(
    opts: Omit<SearchFilters, "mailboxRowids" | "offset"> & {
      account?: string | undefined;
      mailbox?: string | undefined;
    },
    field: GroupField,
  ): Promise<
    | (GroupResult & {
        indexMode: string;
        indexAgeSeconds: number | null;
        walBlind: boolean;
      })
    | null
  > {
    const index = await this.index();
    if (!index) return null;

    // One lookup for the request, read only when something below needs it.
    const lookup =
      opts.account || opts.mailbox || field === "mailbox" ? await this.mailboxLookup() : undefined;
    const mailboxRowids = await this.#targetMailboxRowids(opts, lookup);
    const result = index.groupBy({ ...opts, ...(mailboxRowids ? { mailboxRowids } : {}) }, field);

    // The mailbox lane groups on a rowid, which is an internal handle. Resolve
    // it to the account/mailbox pair every other result speaks in, and only
    // then — a rowid that no longer resolves keeps its count rather than
    // vanishing from the totals.
    const groups =
      field === "mailbox" && lookup
        ? result.groups.map((g) => {
            const entry = g.key === null ? undefined : lookup.get(Number(g.key));
            return entry
              ? { ...g, key: entry.mailbox, label: entry.accountUuid }
              : { ...g, label: g.label ?? null };
          })
        : result.groups;

    return {
      ...result,
      groups,
      indexMode: index.mode,
      indexAgeSeconds: await this.indexAgeSeconds(),
      walBlind: index.mode === "immutable",
    };
  }

  async searchMessages(
    opts: Omit<SearchFilters, "mailboxRowids"> & {
      account?: string | undefined;
      mailbox?: string | undefined;
      /** Free text matched against message BODIES. See body-scan.ts. */
      body?: string | undefined;
    },
    /** Cancels a body scan between two messages; the call then rejects. */
    { signal }: { signal?: AbortSignal | undefined } = {},
  ): Promise<{
    messages: MessageSummary[];
    source: "index" | "index+body-scan";
    indexMode: string;
    indexAgeSeconds: number | null;
    walBlind: boolean;
    bodyScan?: BodyScanReport;
  } | null> {
    const index = await this.index();
    if (!index) return null;

    const lookup = await this.mailboxLookup();
    const byUrl = this.#byUrl(lookup);
    const mailboxRowids = await this.#targetMailboxRowids(opts, lookup);
    const scoped = { ...opts, ...(mailboxRowids ? { mailboxRowids } : {}) };

    const common = {
      indexMode: index.mode,
      indexAgeSeconds: await this.indexAgeSeconds(),
      // immutable=1 cannot see the -wal, so results may lag reality.
      walBlind: index.mode === "immutable",
    };

    if (!opts.body) {
      const rows = index.search(scoped);
      return {
        messages: rows
          .map((r) => this.#rowToSummary(r, byUrl))
          .filter((m): m is MessageSummary => m !== null),
        source: "index" as const,
        ...common,
      };
    }

    /*
     * The body lane. The index narrows, the scan reads only the survivors.
     *
     * Candidates are fetched WITHOUT the caller's limit and offset, because
     * those bound the answer and this needs to bound the work: paging into
     * results that have not been filtered yet would silently drop matches
     * sitting past the first page. One row over the ceiling is enough to know
     * the set is too wide, so ask for exactly that many.
     */
    const bound = this.config.bodyScanMax;
    const candidateRows = index.search({ ...scoped, limit: bound + 1, offset: 0 });

    const accounts = await this.mailboxes.accounts();
    const dirOf = new Map(accounts.map((a) => [a.id, a.directory]));
    const placeOf = new Map<number, { accountUuid: string; mailbox: string }>();
    for (const row of candidateRows) {
      const entry = byUrl.get(row.mailboxUrl);
      if (entry) placeOf.set(row.rowid, entry);
    }

    // One per scan: candidates share a handful of mailboxes, so their
    // directory listings and walks are done once rather than per message.
    const lookupCache = createEmlxLookupCache();
    const outcome = await scanBodies({
      candidates: candidateRows.map((r) => r.rowid),
      term: opts.body,
      bound,
      maxBytes: this.config.bodyScanBytes,
      signal,
      locate: (rowid) => {
        const place = placeOf.get(rowid);
        const directory = place ? dirOf.get(place.accountUuid) : null;
        if (!place || !directory) return null;
        try {
          const found = lookupEmlx({
            accountDirectory: directory,
            mailbox: place.mailbox,
            rowid,
            cache: lookupCache,
          });
          return found.found ? found.path : null;
        } catch {
          // lookupEmlx swallows its own I/O errors; anything reaching here is
          // one bad candidate, and one bad candidate must not take out a query
          // over two thousand of them.
          return null;
        }
      },
    });

    if (outcome.status === "over-bound") {
      return {
        messages: [],
        source: "index+body-scan" as const,
        ...common,
        bodyScan: {
          status: "over-bound",
          candidates: outcome.candidates,
          bound: outcome.bound,
        },
      };
    }

    const hits = new Set(outcome.matched);
    const matchedRows = candidateRows.filter((r) => hits.has(r.rowid));
    const paged = matchedRows.slice(opts.offset, opts.offset + opts.limit);

    return {
      messages: paged
        .map((r) => this.#rowToSummary(r, byUrl))
        .filter((m): m is MessageSummary => m !== null),
      source: "index+body-scan" as const,
      ...common,
      bodyScan: {
        status: "ok",
        candidates: outcome.candidates,
        scanned: outcome.scanned,
        matched: matchedRows.length,
        unreadable: outcome.unreadable,
        elapsedMs: outcome.elapsedMs,
        bound,
      },
    };
  }

  /**
   * The conversation a message is in, oldest first. Past `limit` it is the oldest messages that
   * go, since a thread is read for where it stands; `total` is how many there were.
   */
  async threadOf(
    ref: string,
    limit: number,
  ): Promise<{ total: number; messages: MessageSummary[] } | null> {
    const decoded = decodeRef(ref);
    await this.#admitRefs([decoded]);
    const index = await this.index();
    if (!index) return null;
    // The thread is found by row id alone, which no account scopes: with an
    // allowlist, the row itself must live in an admitted account too.
    let conversationId: number | null;
    if (this.mailboxes.restricted) {
      const row = index.byRowid(decoded.id);
      if (!row) return { total: 0, messages: [] };
      if (!(await this.mailboxes.admitsIndexUrl(row.mailboxUrl))) {
        throw new PreconditionError(
          `Message ref "${ref}" names a message outside the accounts APPLE_MAIL_ACCOUNTS admits.`,
        );
      }
      conversationId = row.conversationId;
    } else {
      conversationId = index.conversationOf(decoded.id);
    }
    if (conversationId === null) return { total: 0, messages: [] };
    const byUrl = this.#byUrl(await this.mailboxLookup());
    // Cut after the rows no visible mailbox holds are dropped, so they take no one's place.
    const messages = index
      .thread(conversationId)
      .map((r) => this.#rowToSummary(r, byUrl))
      .filter((m): m is MessageSummary => m !== null);
    return { total: messages.length, messages: messages.slice(-limit) };
  }

  #rowToSummary(row: MessageRow, byUrl: Map<string, MailboxEntry>): MessageSummary | null {
    const entry = byUrl.get(row.mailboxUrl);
    if (!entry) return null;
    return {
      ...this.#summaryFields(row),
      ref: encodeRef({ accountUuid: entry.accountUuid, mailbox: entry.mailbox, id: row.rowid }),
    };
  }

  #summaryFields(row: MessageRow): Omit<MessageSummary, "ref"> {
    const sender = row.senderName
      ? `${displayName(row.senderName)} <${row.senderAddress ?? ""}>`
      : (row.senderAddress ?? null);
    return {
      subject: row.subject,
      sender,
      dateReceived: row.dateReceived,
      dateSent: row.dateSent,
      read: row.read,
      flagged: row.flagged,
      size: row.size,
    };
  }

  // ── body lane ──────────────────────────────────────────────────────────────

  /**
   * Read a message body.
   *
   * Preferred path is the `.emlx` file on disk, which is instant and gives us
   * the real MIME structure. Falls back to asking Mail for `content` (~250ms),
   * which also covers accounts whose message caching keeps headers only — so a
   * missing file is a slow answer, not a failure.
   */
  async getMessageBody(
    ref: string,
    opts: { maxBodyBytes?: number } = {},
  ): Promise<{
    message: MessageSummary;
    parsed: ParsedMessage | null;
    source: "emlx" | "applescript";
    /** Why the file lane was not used. Present only when it was not. */
    fallbackReason?: string;
  }> {
    const decoded = decodeRef(ref);
    const file = await this.readMessageFile(ref, opts);

    if (file.parsed) {
      // The envelope fields come from the index when it holds the row: the
      // Apple Event this replaces cost ~430 ms on a live Mail, one event per
      // property, for columns the index already has.
      const summary =
        (await this.#indexSummary(decoded)) ?? (await this.getMessages(decoded, [decoded.id]))[0];
      if (summary) return { message: summary, parsed: file.parsed, source: "emlx" };
    }

    const [summary] = await this.getMessages(decoded, [decoded.id], { withContent: true });
    if (!summary) throw new MessageNotFoundError(ref);
    return {
      message: summary,
      parsed: null,
      source: "applescript",
      fallbackReason: file.parsed
        ? "The message file was read, but Mail did not return a summary for it."
        : file.fallbackReason,
    };
  }

  /**
   * The message file alone, parsed, with no Apple Event.
   *
   * For a caller that needs only what the file holds — the attachment manifest
   * — and for whom Mail's scripting interface has no fallback worth waiting
   * for. `fallbackReason` says why there is no file, from an actual lookup.
   */
  async readMessageFile(
    ref: string,
    opts: { maxBodyBytes?: number } = {},
  ): Promise<{ parsed: ParsedMessage; source: "emlx" } | { parsed: null; fallbackReason: string }> {
    const decoded = decodeRef(ref);
    await this.#admitRefs([decoded]);
    const located = await this.#lookupMessageFile(decoded);
    if (!located.found) return { parsed: null, fallbackReason: located.explain };
    const parsed = readEmlx(located.path, {
      maxBodyBytes: opts.maxBodyBytes ?? this.config.bodyMaxBytes,
      partial: located.partial,
      rowid: decoded.id,
    });
    return { parsed, source: "emlx" };
  }

  /**
   * The mailbox the index says a ref's row lives in, when it is in the ref's
   * account, or null: no index, no such row, or a mailbox the account list
   * cannot name.
   */
  async #rowMailbox(ref: MessageRef): Promise<string | null> {
    const row = (await this.index())?.byRowid(ref.id);
    if (!row?.mailboxUrl) return null;
    const where = await this.mailboxes.resolveIndexUrl(row.mailboxUrl);
    return where && where.account.id === ref.accountUuid ? where.mailbox : null;
  }

  /** A ref's envelope fields from the index, keeping the ref the caller passed. */
  async #indexSummary(ref: MessageRef): Promise<MessageSummary | null> {
    const row = (await this.index())?.byRowid(ref.id);
    if (!row) return null;
    if (this.mailboxes.restricted && !(await this.mailboxes.admitsIndexUrl(row.mailboxUrl))) {
      return null;
    }
    return { ...this.#summaryFields(row), ref: encodeRef(ref) };
  }

  async getMessageSource(
    ref: string,
    opts: { offset: number; maxBytes: number },
  ): Promise<
    SourcePage & {
      via: "emlx" | "applescript";
      fallbackReason?: string;
    }
  > {
    const decoded = decodeRef(ref);
    await this.#admitRefs([decoded]);
    const located = await this.#lookupMessageFile(decoded);
    if (located.found) {
      return { ...readEmlxSource(located.path, opts), via: "emlx" };
    }
    const [summary] = await this.getMessages(decoded, [decoded.id], { withSource: true });
    if (!summary) throw new MessageNotFoundError(ref);
    // Paged in UTF-8 bytes like the file lane, not in the string's UTF-16
    // units, so an offset means the same thing whichever lane answers.
    const full = Buffer.from(summary.source ?? "", "utf8");
    return {
      ...pageUtf8(full, opts.offset, opts.maxBytes),
      via: "applescript",
      ...(located.found ? {} : { fallbackReason: located.explain }),
    };
  }

  /**
   * Look for a message's `.emlx`, keeping the reason it was not found.
   *
   * The reason is the point. This lane degrades silently by design — the
   * AppleScript fallback answers most questions — so a lookup that fails for
   * the WRONG reason (a mailbox path we derived incorrectly, say) is invisible
   * and stays invisible. Every caller that reports a degraded read now has the
   * evidence to say which of "no permission", "not cached", and "no such path"
   * it actually was.
   */
  async #lookupMessageFile(ref: MessageRef): Promise<MessageFileLookup> {
    const accounts = await this.accounts();
    const account = accounts.find((a) => a.id === ref.accountUuid);
    if (!account) {
      return { found: false, explain: `No account with id ${ref.accountUuid} is visible.` };
    }
    if (!account.directory) {
      return {
        found: false,
        explain: `Mail did not report an on-disk directory for account "${account.name}".`,
      };
    }
    let lookup: EmlxLookup;
    try {
      lookup = lookupEmlx({
        accountDirectory: account.directory,
        mailbox: ref.mailbox,
        rowid: ref.id,
      });
    } catch (err) {
      // Unexpected: lookupEmlx swallows its own I/O errors. The AppleScript
      // fallback still works, so this is not worth failing the call over.
      return { found: false, explain: err instanceof Error ? err.message : String(err) };
    }
    if (lookup.found) return { found: true, path: lookup.path, partial: lookup.partial };
    // A ref may name the mailbox a message was listed in rather than the one
    // its file is in: a Gmail INBOX holds its messages by label, and their
    // files live under All Mail. The index says where the row itself lives.
    const home = await this.#rowMailbox(ref);
    if (home !== null && home !== ref.mailbox) {
      try {
        const there = lookupEmlx({
          accountDirectory: account.directory,
          mailbox: home,
          rowid: ref.id,
        });
        if (there.found) return { found: true, path: there.path, partial: there.partial };
      } catch {
        // As above: the first lookup's answer stands.
      }
    }
    return {
      found: false,
      lookup,
      explain: await this.#explainMissingFile(account, ref, lookup),
    };
  }

  /**
   * One truthful sentence about why there is no message file.
   *
   * Written because the old text said "Grant Full Disk Access and restart the
   * host app" unconditionally, which sent people to fix a permission that was
   * already granted while the real cause — a mailbox nested under
   * `[Gmail].mbox/` that the flat path join never found — went unmentioned.
   */
  async #explainMissingFile(
    account: MailAccount,
    ref: MessageRef,
    lookup: Extract<EmlxLookup, { found: false }>,
  ): Promise<string> {
    if (lookup.reason === "permission") return FDA_HINT;

    const probed = lookup.probed.slice(0, 3).join(", ");

    if (lookup.reason === "no-mailbox-dir") {
      // Nothing resolved and no EPERM. If we also cannot read the index, a
      // blanket TCC denial is still the likeliest story; otherwise the path is
      // simply wrong, and saying "grant Full Disk Access" would be a lie.
      if (!(await this.locate()).readable) return FDA_HINT;
      return (
        `Full Disk Access is granted, but no mailbox directory for "${ref.mailbox}" was found ` +
        `under ${account.directory}. Probed: ${probed}.`
      );
    }

    /*
     * `no-message-file` means the mailbox directory was listed successfully, so
     * we demonstrably have read access to the mail store. Permission is settled
     * by that evidence and must not be blamed here — not even when the Envelope
     * Index is unreadable for its own reasons.
     */
    const cachesBodies = /all messages/i.test(account.messageCaching ?? "");
    if (!cachesBodies) {
      return (
        `The mailbox directory was found, but message ${ref.id} has no file on disk. Account ` +
        `"${account.name}" caches "${account.messageCaching ?? "unknown"}", so bodies may not be ` +
        `stored locally. Opening the message in Mail downloads it.`
      );
    }
    return (
      `The mailbox directory was found and is readable, but no file for message ${ref.id} exists ` +
      `under ${lookup.mailboxDirs.slice(0, 2).join(", ")}. Probed: ${probed}.`
    );
  }

  /**
   * Walk the message-file lane end to end, per account, and report what broke.
   *
   * This exists because the lane fails silently by construction: every reader
   * falls back to AppleScript, so a lane that has been dead for months looks
   * like a lane that is merely slow. Diagnostics reporting
   * `fullDiskAccess: granted` beside a lane where every file read fails is the
   * misleading part, and this is what replaces the guess with a probe.
   *
   * Deliberately per-account: the failure that motivated it was an account-level
   * layout difference (Gmail nesting its mailboxes under `[Gmail].mbox/`), so a
   * single-account probe would have reported a healthy lane.
   */
  async probeMessageFile(): Promise<
    {
      account: string;
      accountUuid: string;
      status: "ok" | "unreachable" | "headers-only" | "not-probed";
      mailbox?: string;
      rowid?: number;
      path?: string;
      reason?: string;
      probed?: string[];
    }[]
  > {
    let accounts: MailAccount[];
    try {
      accounts = await this.accounts();
    } catch (err) {
      this.#logger?.debug?.("probeMessageFile: no account list", err);
      return [];
    }

    const index = await this.index();
    // No index means no cheap way to name a real message. Firing an Apple Event
    // per account to find one would make diagnostics slower precisely when the
    // index lane is already telling the user what to fix, so we say so instead.
    const noIndex = index
      ? null
      : (this.#indexError ?? (await this.locate()).reason ?? "the search index is unavailable");

    const results = [];
    for (const account of accounts) {
      const base = { account: account.name, accountUuid: account.id };
      if (!account.directory) {
        results.push({
          ...base,
          status: "not-probed" as const,
          reason: "Mail did not report an on-disk directory for this account.",
        });
        continue;
      }
      if (!index) {
        results.push({
          ...base,
          status: "not-probed" as const,
          ...(noIndex ? { reason: noIndex } : {}),
        });
        continue;
      }

      const sample = this.#sampleMessage(index, account);
      if (!sample) {
        results.push({
          ...base,
          status: "not-probed" as const,
          reason: "The search index holds no message for this account.",
        });
        continue;
      }

      const lookup = lookupEmlx({
        accountDirectory: account.directory,
        mailbox: sample.mailbox,
        rowid: sample.rowid,
      });
      const located = { ...base, mailbox: sample.mailbox, rowid: sample.rowid };

      if (lookup.found) {
        // Stat is not enough: it SUCCEEDS on a TCC-protected file, so a lane
        // with no read permission would report `ok`. Read a byte instead.
        try {
          const fd = openSync(lookup.path, "r");
          try {
            readSync(fd, Buffer.alloc(1), 0, 1, 0);
          } finally {
            closeSync(fd);
          }
          results.push({ ...located, status: "ok" as const, path: lookup.path });
        } catch (err) {
          results.push({
            ...located,
            status: "unreachable" as const,
            path: lookup.path,
            reason: `The message file exists but could not be read: ${
              err instanceof Error ? err.message : String(err)
            }`,
          });
        }
        continue;
      }

      const cachesBodies = /all messages/i.test(account.messageCaching ?? "");
      results.push({
        ...located,
        status:
          lookup.reason === "no-message-file" && !cachesBodies
            ? ("headers-only" as const)
            : ("unreachable" as const),
        reason: lookup.reason,
        probed: lookup.probed.slice(0, 3),
      });
    }
    return results;
  }

  /** Cheapest real (mailbox, rowid) pair for an account, straight from the index. */
  #sampleMessage(
    index: EnvelopeIndex,
    account: MailAccount,
  ): { mailbox: string; rowid: number } | null {
    const owned = index.mailboxes().filter((m) => {
      const host = /^[a-z-]+:\/\/([^/]*)/i.exec(m.url)?.[1];
      return host && decodeURIComponent(host) === account.id;
    });
    if (owned.length === 0) return null;

    const [row] = index.search({ mailboxRowids: owned.map((m) => m.rowid), limit: 1, offset: 0 });
    if (!row) return null;

    const path = decodeURIComponent(/^[a-z-]+:\/\/[^/]*\/?(.*)$/i.exec(row.mailboxUrl)?.[1] ?? "");
    if (!path) return null;
    try {
      return { mailbox: this.mailboxes.resolveMailboxName(account, path), rowid: row.rowid };
    } catch {
      // The index knows a mailbox Mail does not list. Probe the raw path — that
      // is exactly the sort of mismatch this probe should surface, not hide.
      return { mailbox: path, rowid: row.rowid };
    }
  }

  /**
   * Save one attachment into the configured directory.
   *
   * The destination is resolved and then checked to be inside
   * `APPLE_MAIL_ATTACHMENT_DIR`, so a filename of `../../.ssh/authorized_keys`
   * lands nowhere. Existing files are never overwritten.
   *
   * When the bytes are not on disk, which on a Gmail account caching messages
   * without their attachments is most older mail, Mail is asked to download
   * the attachment (see `#fetchFromMail`).
   */
  async saveAttachment(
    ref: string,
    requested: string,
    opts: { overwrite?: boolean } = {},
  ): Promise<{ path: string; bytes: number; from: "inline" | "sidecar" | "mail" }> {
    // The list tools report decoded names. Before they did, a name sent as an
    // RFC 2047 encoded word was listed raw, so a caller holding that spelling is
    // still answered, and the file is written under the decoded name. A name
    // with no encoded word in it, which is every plain one, passes unchanged.
    const filename = decodeEncodedWords(requested);
    const decoded = decodeRef(ref);
    await this.#admitRefs([decoded]);
    const located = await this.#lookupMessageFile(decoded);
    if (!located.found) {
      throw new PreconditionError(
        `The message file was not found, so its attachments are not reachable. ${located.explain}`,
        { probed: located.lookup?.probed.slice(0, 3) ?? [] },
      );
    }

    // The confinement, the symlink resolution and the atomic create all live in
    // `writeConfinedFile` — this surface had its own copy, as did Notes and
    // Messages, and all three shared the same two holes.
    //
    // The path is still settled BEFORE the attachment is extracted, which is
    // why the bytes go in as a function. Extraction parses the whole message
    // file and may walk the sidecar tree, and doing that first meant a refusal
    // was paid for with all of that work.
    let from: "inline" | "sidecar" = "inline";
    try {
      const written = writeConfinedFile({
        root: this.config.attachmentDir,
        name: filename,
        bytes: () => {
          const extracted = extractAttachment(located.path, filename, decoded.id);
          from = extracted.from;
          return extracted.bytes;
        },
        overwrite: opts.overwrite ?? false,
        settingName: "APPLE_MAIL_ATTACHMENT_DIR",
      });
      return { ...written, from };
    } catch (error) {
      if (!(error instanceof AttachmentNotStoredError)) throw error;
    }

    // A download can take seconds, so an existing destination is refused
    // before paying for one. This check is only the early answer: the `wx`
    // create in `writeConfinedFile` is still what enforces it.
    const dest = resolvePath(this.config.attachmentDir, basename(filename));
    if (!opts.overwrite && existsSync(dest)) {
      throw new PreconditionError(`${dest} already exists; refusing to overwrite it.`);
    }

    const bytes = await this.#fetchFromMail(decoded, filename);
    const written = writeConfinedFile({
      root: this.config.attachmentDir,
      name: filename,
      bytes,
      overwrite: opts.overwrite ?? false,
      settingName: "APPLE_MAIL_ATTACHMENT_DIR",
    });
    return { ...written, from: "mail" };
  }

  /**
   * Have Mail download an attachment it has not fetched, and return its bytes.
   *
   * Mail's `save` fetches the attachment from the server, and keeps it in its
   * own store as well, so the next save finds the sidecar on disk.
   *
   * Mail writes into a staging folder of ours inside the attachment directory,
   * never the destination itself: its `save` overwrites and follows symlinks,
   * which is exactly what `writeConfinedFile` refuses. The staging file gets a
   * fixed name, keeping only a sanitised extension, so no part of a caller's
   * filename becomes a path Mail writes to. The folder goes whatever happens.
   *
   * Not retried on a busy answer: -1712 is also what a timed-out Apple Event
   * returns, and retrying a slow download would only double the wait.
   */
  async #fetchFromMail(ref: MessageRef, filename: string): Promise<Buffer> {
    mkdirSync(this.config.attachmentDir, { recursive: true });
    const staging = mkdtempSync(join(this.config.attachmentDir, ".cupertino-download-"));
    try {
      const ext = extname(basename(filename)).replace(/[^A-Za-z0-9.]/g, "");
      const target = join(staging, `attachment${ext}`);
      // Every failure keeps what the caller has to know first: the bytes are
      // not on disk. Mail's part is the reason it could not repair that.
      const notStored = `The attachment "${filename}" is not stored locally, and`;
      let answer: unknown;
      try {
        answer = await this.runner.run<unknown>(
          FETCH_ATTACHMENT,
          {
            accountUuid: ref.accountUuid,
            mailbox: ref.mailbox,
            id: ref.id,
            filename,
            dest: target,
          },
          { timeoutMs: Math.max(FETCH_TIMEOUT_MS, this.config.osascriptTimeoutMs) },
        );
      } catch (error) {
        if (error instanceof MailNotRunningError) {
          throw new PreconditionError(
            `${notStored} Mail is needed to download it. ${error.message}`,
          );
        }
        // The generic advice, raising the osascript budget, cannot outlast
        // Mail's own reply deadline. Mail usually goes on downloading, and keeps
        // what it fetched, so a later save finds it on disk.
        if (error instanceof OsascriptTimeoutError) {
          throw new PreconditionError(
            `${notStored} Mail did not finish downloading it in time. It may still be ` +
              "downloading: try again in a minute, or open the message in Mail.",
          );
        }
        if (error instanceof ProtocolError) {
          throw new ProtocolError(`${notStored} Mail could not download it: ${error.message}`, {
            ...error.details,
          });
        }
        throw error;
      }

      if (!isFetchAnswer(answer)) {
        throw new ProtocolError(
          `${notStored} Mail's answer to the download was not one save_attachment can read: ` +
            `${String(JSON.stringify(answer ?? null)).slice(0, 200)}.`,
        );
      }
      if (!answer.saved) {
        if (answer.reason === "ambiguous") {
          throw new PreconditionError(
            `${notStored} this message has ${answer.count} attachments named "${filename}", so ` +
              "there is no telling which one to have Mail download. Save it from Mail.",
          );
        }
        if (answer.reason === "none") {
          const listed = answer.names.length > 0 ? answer.names.join(", ") : "none";
          throw new PreconditionError(
            `${notStored} Mail lists no attachment by that name on this message, so it cannot ` +
              `download it. Mail lists: ${listed}.`,
          );
        }
        throw new PreconditionError(
          `${notStored} Mail could not download "${filename}": ${answer.error}. Check that Mail ` +
            "is online and the account is enabled.",
        );
      }

      // Mail is told the exact path. Should it pick its own name, it is still
      // the only entry in a folder nobody else knows about. Only a regular
      // file counts: a folder (a bundle saved as one) is not bytes to copy.
      const entries = readdirSync(staging);
      const candidate = existsSync(target)
        ? target
        : entries.length === 1
          ? join(staging, entries[0]!)
          : null;
      const written = candidate && lstatSync(candidate).isFile() ? candidate : null;
      if (!written) {
        throw new PreconditionError(
          `${notStored} Mail reported saving "${filename}" but wrote no file. Opening the ` +
            "message in Mail downloads it.",
        );
      }
      const bytes = readFileSync(written);
      if (bytes.length === 0) {
        throw new PreconditionError(
          `${notStored} Mail saved "${filename}" as an empty file, so it did not download it. ` +
            "Check that Mail is online and the account is enabled.",
        );
      }
      return bytes;
    } finally {
      // Never let the cleanup replace the answer. After a timeout Mail may
      // still be writing here, which can fail the removal.
      try {
        rmSync(staging, { recursive: true, force: true });
      } catch {
        this.#logger?.warn?.(`could not remove the download staging folder ${staging}`);
      }
    }
  }

  // ── write lane ─────────────────────────────────────────────────────────────
  // Every mutation reports the state Mail re-read after the change. Verifying a
  // write against the search index instead would race Mail's own update of it.

  /**
   * Set flags across refs, one Apple Event per distinct mailbox.
   *
   * This and the move and delete below settle each mailbox on its own (see
   * core's `settleGroups`): a mailbox whose script throws gets a failed row
   * per ref while the mailboxes already changed keep theirs, and `unknown`
   * counts refs whose script timed out mid-change.
   */
  async setFlags(
    refs: string[],
    flags: { read?: boolean; flagged?: boolean; flagIndex?: number; junk?: boolean },
  ): Promise<{ changed: number; failed: number; unknown?: number; results: unknown[] }> {
    const decoded = refs.map((r) => decodeRef(r));
    await this.#admitRefs(decoded);
    const groups = groupRefsByMailbox(decoded);
    const { rows, unknown } = await settleGroups(groups.values(), refsOfGroup, async (group) => {
      const first = group[0];
      if (!first) return [];
      const res = await withBusyRetry(() =>
        this.runner.run<{ mailbox: string; results: { id: number; ok: boolean }[] }>(SET_FLAGS, {
          accountUuid: first.accountUuid,
          mailbox: first.mailbox,
          ids: group.map((r) => r.id),
          ...flags,
        }),
      );
      return res.results.map((r) => ({
        ref: encodeRef({ accountUuid: first.accountUuid, mailbox: first.mailbox, id: r.id }),
        ...r,
      }));
    });
    return {
      changed: rows.filter((r) => r.ok === true).length,
      failed: rows.filter((r) => r.ok === false).length,
      ...(unknown ? { unknown } : {}),
      results: rows,
    };
  }

  async moveMessages(
    refs: string[],
    opts: { destinationMailbox: string; destinationAccount?: string },
  ): Promise<{
    moved: number;
    failed: number;
    unknown?: number;
    destination: string;
    results: unknown[];
  }> {
    const decoded = refs.map((r) => decodeRef(r));
    await this.#admitRefs(decoded);
    const destAccount = opts.destinationAccount
      ? await this.mailboxes.resolveAccount(opts.destinationAccount)
      : null;
    const groups = groupRefsByMailbox(decoded);
    let destination = opts.destinationMailbox;

    const { rows, unknown } = await settleGroups(groups.values(), refsOfGroup, async (group) => {
      const first = group[0];
      if (!first) return [];
      const res = await withBusyRetry(() =>
        this.runner.run<{
          destination: string;
          destinationAccountUuid: string;
          results: { id: number; ok: boolean; newId: number | null }[];
        }>(MOVE_MESSAGES, {
          accountUuid: first.accountUuid,
          mailbox: first.mailbox,
          ids: group.map((r) => r.id),
          destMailbox: opts.destinationMailbox,
          destAccountUuid: destAccount?.id ?? null,
        }),
      );
      destination = res.destination;
      return res.results.map((r) => ({
        previousRef: encodeRef({
          accountUuid: first.accountUuid,
          mailbox: first.mailbox,
          id: r.id,
        }),
        // A moved message has a new row id, so the old ref is dead. Null here
        // means Mail moved it but we could not re-locate it by Message-ID.
        ref:
          r.ok && r.newId
            ? encodeRef({
                accountUuid: res.destinationAccountUuid || first.accountUuid,
                mailbox: res.destination,
                id: r.newId,
              })
            : null,
        ...r,
      }));
    });
    // A row for a mailbox whose script threw names the message it was given,
    // which is the previous ref here: `ref` is the fresh one, and there is none.
    const results = rows.map((r) =>
      "previousRef" in r ? r : { ...r, previousRef: r.ref, ref: null },
    );
    return {
      moved: rows.filter((r) => r.ok === true).length,
      failed: rows.filter((r) => r.ok === false).length,
      ...(unknown ? { unknown } : {}),
      destination,
      results,
    };
  }

  async deleteMessages(refs: string[]): Promise<{
    deleted: number;
    failed: number;
    unknown?: number;
    movedToTrash: boolean | null;
    results: unknown[];
  }> {
    const decoded = refs.map((r) => decodeRef(r));
    await this.#admitRefs(decoded);
    const groups = groupRefsByMailbox(decoded);
    let movedToTrash: boolean | null = null;

    const { rows, unknown } = await settleGroups(groups.values(), refsOfGroup, async (group) => {
      const first = group[0];
      if (!first) return [];
      const res = await withBusyRetry(() =>
        this.runner.run<{ movedToTrash: boolean | null; results: { id: number; ok: boolean }[] }>(
          DELETE_MESSAGES,
          { accountUuid: first.accountUuid, mailbox: first.mailbox, ids: group.map((r) => r.id) },
        ),
      );
      movedToTrash = res.movedToTrash;
      return res.results.map((r) => ({
        ref: encodeRef({ accountUuid: first.accountUuid, mailbox: first.mailbox, id: r.id }),
        ...r,
      }));
    });
    return {
      deleted: rows.filter((r) => r.ok === true).length,
      failed: rows.filter((r) => r.ok === false).length,
      ...(unknown ? { unknown } : {}),
      movedToTrash,
      results: rows,
    };
  }

  /**
   * Create a mailbox.
   *
   * ## Why the cache is dropped afterwards
   *
   * `MailboxMap` caches each account together with its mailbox NAMES, and
   * `resolveMailboxName` answers out of that cache. A mailbox created here and
   * used as a move destination in the next call would resolve against a list
   * taken before it existed, so the move would fail with "no destination
   * mailbox" naming a mailbox this server had just made. Invalidating is not an
   * optimisation detail; it is what makes create-then-move work.
   */
  async createMailbox(
    name: string,
    account?: string,
  ): Promise<{
    created: boolean;
    name: string;
    account: string | null;
    accountUuid: string | null;
    note?: string;
  }> {
    const trimmed = name.trim();
    if (!trimmed) {
      throw new PreconditionError("A mailbox name cannot be empty or only whitespace.");
    }
    /*
     * Mail reads "/" as the hierarchy separator, so an empty segment asks for a
     * mailbox with no name somewhere in the path. Mail's own answer to that is
     * inconsistent across account types — sometimes a silent no-op, sometimes a
     * mailbox that cannot be selected — and neither is something the caller can
     * clean up from here.
     */
    if (trimmed.split("/").some((segment) => segment.trim() === "")) {
      throw new PreconditionError(
        `"${name}" has an empty path segment. "/" separates levels, so a name may not start or ` +
          'end with it, e.g. "Projects/Cupertino".',
      );
    }

    const resolved = account ? await this.mailboxes.resolveAccount(account) : null;
    const result = await withBusyRetry(() =>
      this.runner.run<{
        created: boolean;
        name: string;
        account: string | null;
        accountUuid: string | null;
        note?: string;
      }>(CREATE_MAILBOX, {
        name: trimmed,
        accountUuid: resolved?.id ?? null,
      }),
    );
    this.mailboxes.invalidate();
    return result;
  }

  /**
   * Change a saved draft, editing it where its window is open and rebuilding
   * it where it is not.
   *
   * ## Two lanes, and the order between them is the whole point
   *
   * **Editing the open composer comes first.** A draft whose composer is still
   * on screen — which is every draft this server has just written, because
   * nothing here closes one — can have its body replaced in that window, and
   * the save lands on the same draft. Threading, attachments and the quoted
   * original survive because nothing is remade. See `revise.ts`.
   *
   * **Rebuilding is the fallback**, for a draft whose window is closed. A reply
   * is reopened as a reply to its original and filled with the draft's own
   * HTML and files; the old draft is deleted only once the new one is confirmed
   * in Drafts. See `rebuild.ts`. A new subject can only be set this way, so it
   * is refused while the draft's window is open, rather than closing it.
   *
   * With no accessibility lane — a package installed from npm and run by hand —
   * there is no window to fill, and a body rewrite goes to `UPDATE_DRAFT`,
   * which recreates the draft by assigning it and costs exactly what it always
   * did, refusing a reply or a draft carrying attachments.
   *
   * The refusals on both lanes come back as ordinary results carrying
   * `replaced: false` rather than as thrown errors: a caller that cannot rewrite
   * this draft still wants to know WHY and what to do instead, and both travel
   * better as data than as a message string.
   *
   * What is enforced here instead is the shape of the request, before Mail is
   * touched at all: an empty body would silently blank a draft the user wrote,
   * which is the one outcome nothing downstream could distinguish from success.
   */
  async updateDraft(
    target: { ref?: string | undefined; composer?: string | undefined },
    opts: {
      body?: string | undefined;
      edits?: { find: string; replace: string }[] | undefined;
      subject?: string | undefined;
      attachments?: string[] | undefined;
    },
  ): Promise<Record<string, unknown>> {
    if (target.ref !== undefined && target.composer !== undefined) {
      throw new PreconditionError(
        "Pass either ref or composer, not both: a ref finds the draft's window by its content, " +
          "and a composer handle already names the window.",
      );
    }
    if (opts.body !== undefined && opts.edits !== undefined) {
      throw new PreconditionError(
        "Pass either body or edits, not both: a body replaces the whole text and edits change " +
          "only what they match.",
      );
    }
    if (opts.body === undefined && !opts.edits?.length && !opts.attachments?.length) {
      throw new PreconditionError(
        "Nothing to change: pass a body, edits, attachments, or a combination. A new subject " +
          "alone needs a body.",
      );
    }
    if (opts.body !== undefined && !opts.body.trim()) {
      throw new PreconditionError(
        "A replacement body cannot be empty. Blanking a draft and reporting success is " +
          "indistinguishable from having written it, so it is refused here rather than done. " +
          "Delete the draft with apple_mail_delete_messages if that is what you meant.",
      );
    }
    // Never sent from here, so a file needs only writes -- as on a compose draft.
    const attachments = this.#resolveAttachments(opts.attachments, false);

    // A handle, or no target at all: the composer is addressed directly, and
    // nothing about the saved draft is needed or asked.
    if (target.ref === undefined) {
      if (opts.subject !== undefined) {
        throw new PreconditionError(
          "A new subject can only be set by rebuilding a saved draft, which needs its ref. " +
            "Editing a composer by handle, or the one open, leaves the subject as it is.",
        );
      }
      if (!this.#ax)
        return nativeOnlyRefusal(
          target.composer !== undefined
            ? "Editing a composer by handle"
            : "Editing the open composer",
        );
      return released(
        this.#ax,
        await this.#editComposerDirectly(this.#ax, target.composer, opts, attachments),
      );
    }
    // Edits are the native verb's, and the System Events route has no way to make them.
    if (opts.edits !== undefined && !this.#ax)
      return nativeOnlyRefusal("Editing by find and replace");

    const decoded = decodeRef(target.ref);
    await this.#admitRefs([decoded]);
    const decodedTarget = {
      accountUuid: decoded.accountUuid,
      mailbox: decoded.mailbox,
      id: decoded.id,
    };

    if (this.#ax) {
      const lane = this.#ax;
      const facts = await withBusyRetry(() =>
        this.runner.run<DraftFacts>(DRAFT_FACTS, {
          ...decodedTarget,
          subject: opts.subject ?? null,
        }),
      );
      const subjectChanging = opts.subject !== undefined && opts.subject !== facts.subject;
      if (subjectChanging) {
        // The subject field is not typed into, so a new subject is set by
        // rebuilding, and rebuilding beside the draft's own open window would
        // leave two. Closing that window is the person's to do.
        const reach = await lane.reach();
        const open = reach.ok
          ? (await lane.composers()).filter((c) => c.subject === facts.subject)
          : [];
        if (open.length > 0) {
          return {
            replaced: false,
            degraded: true,
            method: "rebuild",
            capability: "composer",
            reason:
              `The draft's window is open in Mail (${open.map((c) => c.composer).join(", ")}), ` +
              "and a new subject can only be set by rebuilding the draft, which needs that " +
              "window closed: close the draft's window first, then change the subject. " +
              "Nothing was changed.",
            hint:
              "Save and close the draft's window in Mail, then try again; or leave the subject " +
              "out to edit the open window.",
            composers: open.map((c) => ({ composer: c.composer, subject: c.subject })),
          };
        }
      } else {
        const edited = await reviseDraftInPlace(lane, facts, {
          // An excluded account's window under the same subject is not this draft, and its text
          // is not to be quoted in a refusal.
          composers: async () =>
            (await this.#composersIn(lane)).filter((c) => c.standing !== "excluded"),
          body: opts.body,
          edits: opts.edits,
          attachments,
        });
        // Null, and only null, means there was no composer to edit.
        if (edited) return released(lane, edited);
      }
      const rebuilt = await rebuildDraft(
        {
          lane,
          runner: this.runner,
          messageFile: async (ref) => {
            const located = await this.#lookupMessageFile(ref);
            return located.found
              ? { found: true, path: located.path }
              : { found: false, explain: located.explain };
          },
          findOriginal: (messageId, accountUuid) =>
            this.#findByMessageIdHeader(messageId, accountUuid),
        },
        decodedTarget,
        {
          facts,
          body: opts.body,
          edits: opts.edits,
          subject: opts.subject,
          attachments,
        },
      );
      return released(lane, this.#give(rebuilt));
    }

    // No accessibility lane from here on. Recreating writes a body, so with
    // none to write there is nothing to make the replacement from.
    if (opts.body === undefined) {
      const gone =
        "none is open for this one that this server can reach: it was not started by Cupertino";
      const subjectChanging = opts.subject !== undefined;
      return {
        replaced: false,
        degraded: true,
        method: "recreate",
        capability: "composer",
        reason: subjectChanging
          ? "A new subject can only be set by recreating the draft, and recreating it needs a " +
            "body to write. Nothing was changed."
          : `Files can only be added to a draft through its composer window, and ${gone}. ` +
            "Nothing was changed.",
        hint: subjectChanging
          ? "Pass the body as well, or run the Mail server from Cupertino.app."
          : "Run the Mail server from Cupertino.app, or pass a body too: recreating a draft " +
            "that is not a reply and carries no files of its own attaches them to the replacement.",
      };
    }

    return withBusyRetry(() =>
      this.runner.run<Record<string, unknown>>(UPDATE_DRAFT, {
        ...decodedTarget,
        body: opts.body,
        subject: opts.subject ?? null,
        attachments,
        handBack: this.config.handBackAfterDraft,
      }),
    );
  }

  /**
   * The message a reply answers, by the Message-ID in its `In-Reply-To`.
   *
   * Through the Envelope Index's `message_global_data.message_id_header`, and
   * only a row in the draft's own account (`pickOriginal`). Says which way it
   * failed, because a rebuild refuses on each and the reason is what the person
   * acts on.
   */
  async #findByMessageIdHeader(messageId: string, accountUuid: string): Promise<OriginalLookup> {
    const index = await this.index();
    if (!index) return { missing: "index" };
    const rows = index.findByMessageIdHeader(messageId);
    if (rows === null) return { missing: "column" };
    if (rows.length === 0) return { missing: "not-found" };
    const lookup = await this.mailboxLookup();
    return pickOriginal(rows, (mailbox) => lookup.get(mailbox), accountUuid);
  }

  /**
   * Edit a composer named by handle, or the only one open, with no saved draft
   * to compare it with.
   *
   * There are no facts to check the window against, so none are sent: the caller
   * either named the handle or there was exactly one window to mean. Anything
   * else is refused with the choices listed, and the refusal touches nothing.
   */
  async #editComposerDirectly(
    lane: MailAxLane,
    handle: string | undefined,
    opts: {
      body?: string | undefined;
      edits?: { find: string; replace: string }[] | undefined;
    },
    attachments: string[],
  ): Promise<Record<string, unknown>> {
    const reach = await lane.reach();
    if (!reach.ok && reach.refusal !== null) {
      // The app declining to lend, not a missing grant: see `MailAxLane.reach`.
      return {
        replaced: false,
        degraded: true,
        method: "inPlace",
        capability: "accessibility",
        reason:
          "Cupertino would not lend Mail its Accessibility driver, which is the only route into " +
          `an open composer, so nothing was edited. The app said: ${reach.refusal}`,
        hint: "Open Cupertino to see why; this is not an Accessibility grant.",
      };
    }
    if (!reach.ok) {
      return {
        replaced: false,
        degraded: true,
        method: "inPlace",
        capability: "accessibility",
        reason: MailAxLane.grantMessage("edit"),
        hint: MailAxLane.nothingWritten,
      };
    }
    const all = await this.#composersIn(lane);
    // One whose From cannot be read now (a tab Mail is not showing) is edited only by a handle
    // this server gave out. Handles are numbered, so any other is a guess.
    const open = all.filter(
      (c) =>
        c.standing === "admitted" ||
        (c.standing === "unknown" && c.composer === handle && this.#given.has(handle)),
    );
    const withheld = all.length - open.length;
    let chosen = handle;
    if (
      withheld > 0 &&
      (chosen === undefined
        ? open.length === 0
        : all.some((c) => c.composer === chosen) && !open.some((c) => c.composer === chosen))
    ) {
      return {
        replaced: false,
        degraded: true,
        method: "inPlace",
        capability: "composer",
        reason:
          (chosen === undefined
            ? "The compose windows open in Mail are"
            : `The composer ${chosen} is`) +
          " from an account APPLE_MAIL_ACCOUNTS leaves out, or one that could not be read. " +
          "Nothing was changed.",
        hint: "Only the person can change which accounts are visible, in Cupertino's settings.",
      };
    }
    if (chosen === undefined) {
      if (open.length === 0) {
        return {
          replaced: false,
          degraded: true,
          method: "inPlace",
          capability: "composer",
          reason: "No compose window is open in Mail. Nothing was changed.",
          hint: "Open the draft in Mail, or pass the ref of a saved draft.",
        };
      }
      if (open.length > 1) {
        const listed = open.map((c) => `${c.composer} ("${c.subject}")`).join(", ");
        return {
          replaced: false,
          degraded: true,
          method: "inPlace",
          capability: "composer",
          reason:
            `${open.length} compose windows are open in Mail (${listed}), and without a ref or a ` +
            "composer handle there is no telling which is meant. Nothing was changed.",
          hint: "Pass one of these handles as composer.",
          composers: open.map((c) => ({ composer: c.composer, subject: c.subject })),
        };
      }
      chosen = (open[0] as { composer: string }).composer;
    }
    // A handle Mail's tab rebuild re-bound may name another draft, and with no
    // saved draft to compare it with there is nothing to send as `expectHead`.
    // The app would refuse it the same way; refusing here spares the round
    // trip and says what to do instead.
    const named = open.find((c) => c.composer === chosen);
    if (named?.rebound === true) {
      return {
        replaced: false,
        degraded: true,
        method: "inPlace",
        capability: "identity",
        reason:
          `The composer ${chosen}${named.standing === "admitted" ? ` ("${named.subject}")` : ""} is a tab whose window Mail rebuilt since ` +
          "it was listed, so its handle was re-bound to the tab carrying its title, which may " +
          "be another draft. Nothing was changed.",
        hint:
          "Edit the draft by its saved draft's ref (apple_mail_list_open_drafts gives them under " +
          "`savedDrafts`), which checks its text first. A moved handle stays reference-only " +
          "until its text is proved: once an edit by ref has read it back, list the open drafts " +
          "again and the handle edits on its own.",
      };
    }
    const answer = await lane.editComposer({
      composer: chosen,
      ...(opts.edits !== undefined ? { edits: opts.edits } : {}),
      ...(opts.body !== undefined ? { body: opts.body } : {}),
      ...(attachments.length > 0 ? { attachments } : {}),
      save: true,
    });
    if (answer.replaced !== true) return answer;
    const subject = open.find((c) => c.composer === chosen)?.subject;
    return {
      ...(subject !== undefined ? { subject } : {}),
      ...(opts.body !== undefined ? { bodyLength: opts.body.length } : {}),
      attachmentsAdded: Array.isArray(answer.filesAdded) ? answer.filesAdded.length : 0,
      ...answer,
    };
  }

  /**
   * The drafts being written right now: every compose window open in Mail.
   *
   * Read from the windows, because nothing else sees them all — see
   * `MailAxLane.composers`. Each one is paired with the saved copies Mail
   * has autosaved under the same subject in a Drafts mailbox, which is where
   * the recipients' ADDRESSES are (the window only shows names) and what
   * `updateDraft` takes by ref (the window's own handle is `composer`). The pairing is by subject, so it is offered as
   * candidates rather than asserted; `updateDraft` matches content before it
   * touches anything, so a wrong candidate is refused rather than edited.
   */
  async listOpenDrafts(
    opts: { quoteChars?: number | undefined } = {},
  ): Promise<Record<string, unknown>> {
    if (!this.#ax) {
      return {
        degraded: true,
        capability: "accessibility",
        drafts: [],
        reason:
          "Open compose windows can only be read through Cupertino's Accessibility lane, and " +
          "this server was not started by Cupertino. Nothing was read, so this does NOT mean " +
          "no draft is open.",
        hint: "Run the Mail server from Cupertino.app to use this tool.",
      };
    }
    const reach = await this.#ax.reach();
    if (!reach.ok && reach.refusal !== null) {
      return {
        degraded: true,
        capability: "accessibility",
        drafts: [],
        reason:
          "Cupertino would not lend its Accessibility driver, so nothing was checked — this " +
          `does NOT mean no draft is open. The app said: ${reach.refusal}`,
        hint: "Open Cupertino to see why; this is not an Accessibility grant.",
      };
    }
    if (!reach.ok) {
      return {
        degraded: true,
        capability: "accessibility",
        drafts: [],
        reason: MailAxLane.grantMessage("list"),
        hint:
          "Nothing was read, so this does NOT mean no draft is open. Run apple_mail_diagnostics " +
          "once Accessibility is on.",
      };
    }

    const all = await this.#composersIn(this.#ax, opts.quoteChars);
    const composers = all.filter((c) => c.standing === "admitted");
    const withheld = all.length - composers.length;
    const index = composers.length > 0 ? await this.index() : null;
    const drafts = [];
    for (const { standing: _, ...composer } of composers) {
      this.#given.add(composer.composer);
      drafts.push({
        ...composer,
        savedDrafts: index ? await this.#savedDrafts(composer.subject) : null,
      });
    }
    const others =
      withheld === 0
        ? ""
        : `${withheld} other compose window${withheld === 1 ? " is" : "s are"} open and not ` +
          "shown: from an account APPLE_MAIL_ACCOUNTS leaves out, or one that could not be " +
          "read, as for a tab Mail is not showing.";
    return {
      drafts,
      ...(withheld > 0 ? { withheld } : {}),
      note:
        composers.length === 0
          ? others || "No compose window is open in Mail."
          : "`composer` is the window's handle, which apple_mail_update_draft takes to edit that " +
            "window directly. Recipients are the names Mail shows in the window, not addresses — read a saved " +
            "draft with apple_mail_get_message for those. `savedDrafts` are the copies Mail has " +
            "autosaved under the same subject, newest first: a composer opened seconds ago may " +
            "have none yet, and the newest one can lag what the window shows. The window is " +
            "the current text." +
            (composers.some((c) => c.tab === "background")
              ? " Mail shows these drafts as tabs of one window. A draft with " +
                '`tab: "background"` is a tab it is not showing: its text, quote and recipients ' +
                "are null because reading them would mean switching tabs, which listing never " +
                'does. They are read once it is the selected tab (`tab: "selected"`): select it ' +
                "in Mail and list again, or edit it with apple_mail_update_draft, which selects " +
                "its tab and checks it, and once the edit is saved leaves that tab shown in " +
                "place of the one that was: tell the person which draft Mail now shows."
              : "") +
            (composers.some((c) => c.onAnotherDesktop === true)
              ? " A draft with `onAnotherDesktop: true` is on a desktop that is not the one " +
                "shown (another Space, or Mail in full screen): it is read where it is, and " +
                "editing it with apple_mail_update_draft brings Mail forward on that desktop " +
                "first, which switches the person's screen to it."
              : "") +
            (composers.some((c) => c.rebound === true)
              ? " A draft with `rebound: true` is a tab whose window Mail rebuilt since its " +
                "handle was given, so the handle may now name another draft under the same " +
                "title: it stays reference-only until its text is proved. Edit it by a ref " +
                "from `savedDrafts`, which checks its text; after that verified edit, list " +
                "again and the handle edits on its own."
              : "") +
            (index ? "" : " `savedDrafts` is null because the search index cannot be read.") +
            (others ? ` ${others}` : ""),
    };
  }

  /** Every compose window open, with where its account stands: see `senderStandings`. */
  async #composersIn(lane: MailAxLane, quoteChars?: number) {
    const all = await lane.composers(quoteChars);
    const standings = await this.mailboxes.senderStandings(all.map((c) => c.from));
    return all.map((c, at) => ({ ...c, standing: standings[at] ?? "unknown" }));
  }

  /** Notes the window a draft of ours was left in, so its handle is known later. */
  #give<T extends Record<string, unknown>>(result: T): T {
    if (typeof result["composer"] === "string") this.#given.add(result["composer"]);
    return result;
  }

  /** Drafts-mailbox messages carrying exactly this subject, newest first. */
  async #savedDrafts(subject: string): Promise<{ ref: string; saved: string | null }[]> {
    if (!subject) return [];
    try {
      const found = await passively(() =>
        this.searchMessages({ subject, mailbox: "Drafts", limit: 10, offset: 0 }),
      );
      return (found?.messages ?? [])
        .filter((m) => m.subject === subject)
        .map((m) => ({ ref: m.ref, saved: m.dateSent ?? m.dateReceived }));
    } catch (err) {
      this.#logger?.debug?.("listOpenDrafts: could not search Drafts", err);
      return [];
    }
  }

  async checkForNewMail(account?: string): Promise<unknown> {
    const resolved = account ? await this.mailboxes.resolveAccount(account) : null;
    return this.runner.run(CHECK_FOR_NEW_MAIL, { accountUuid: resolved?.id ?? null });
  }

  async sendMessage(opts: {
    account?: string;
    to: string[];
    cc: string[];
    bcc: string[];
    subject: string;
    body: string;
    attachments?: string[];
    sendNow: boolean;
  }): Promise<unknown> {
    // Before the account, so a call that could never go out asks Mail nothing.
    const attachments = this.#resolveAttachments(opts.attachments, opts.sendNow);
    const account = opts.account ? await this.mailboxes.resolveAccount(opts.account) : null;
    /*
     * Natively when the app hosts this server: the body is pasted, because
     * assigning it — which is all SEND_MESSAGE can do — makes Mail wrap it in a
     * quotation that recipients see (the 2026-10-21 incident). A message with no
     * subject goes natively too when the verb can do all of it, filling and
     * saving a draft. Sending one, or saving one with nothing to fill, needs a
     * key aimed by the window's title, and a subjectless one is titled in the
     * locale: those stay on the old path.
     */
    const native =
      opts.subject.trim() !== "" || (!opts.sendNow && (opts.body !== "" || attachments.length > 0));
    if (this.#ax && native) {
      const made = await composeNatively(this.#ax, this.runner, {
        mode: "new",
        accountUuid: account?.id ?? null,
        subject: opts.subject,
        senderAddress: account?.emailAddresses[0] ?? null,
        body: opts.body,
        to: opts.to,
        cc: opts.cc,
        bcc: opts.bcc,
        attachments,
        sendNow: opts.sendNow,
      });
      return this.#give(made);
    }
    return this.runner.run(SEND_MESSAGE, {
      senderAddress: account?.emailAddresses[0] ?? null,
      to: opts.to,
      cc: opts.cc,
      bcc: opts.bcc,
      subject: opts.subject,
      body: opts.body,
      attachments,
      sendNow: opts.sendNow,
      handBack: this.config.handBackAfterDraft,
    });
  }

  async replyOrForward(
    ref: string,
    opts: {
      mode: "reply" | "forward";
      body?: string;
      to?: string[];
      replyToAll?: boolean;
      attachments?: string[];
      sendNow: boolean;
    },
  ): Promise<unknown> {
    const attachments = this.#resolveAttachments(opts.attachments, opts.sendNow);
    const decoded = decodeRef(ref);
    await this.#admitRefs([decoded]);
    const params = {
      accountUuid: decoded.accountUuid,
      mailbox: decoded.mailbox,
      id: decoded.id,
      mode: opts.mode,
      body: opts.body ?? null,
      to: opts.to ?? [],
      replyToAll: opts.replyToAll ?? false,
      attachments,
      sendNow: opts.sendNow,
    };
    // The native lane when the app is hosting this server, and the System Events
    // one otherwise. Both are kept because the npm packages are published
    // artifacts that have to work with no Cupertino on the machine — the
    // difference a person sees is that the native path needs ONE grant where
    // the other needs two.
    if (this.#ax) return this.#give(await composeNatively(this.#ax, this.runner, params));
    return this.runner.run(REPLY_OR_FORWARD, {
      ...params,
      handBack: this.config.handBackAfterDraft,
    });
  }

  /**
   * The files a compose call names, checked before Mail is asked anything.
   *
   * Two bounds, and the tool layer relies on both being here rather than in it.
   * The gate: attaching to a draft needs only writes, because a person sees the
   * file before it goes, but attaching and sending at once needs
   * `allowFileSend` -- see config.ts. The shape: absolute, present, a regular
   * file, so a directory or a dangling path fails with a sentence here rather
   * than as an Apple Event error out of Mail.
   */
  #resolveAttachments(paths: string[] | undefined, sendNow: boolean): string[] {
    if (!paths?.length) return [];
    if (sendNow && !this.config.allowFileSend) {
      throw new PreconditionError(
        "Sending a local file immediately is off. Leave out sendNow to open a draft with the " +
          "attachments for the user to review and send, or set APPLE_MAIL_ALLOW_FILE_SEND=1 to " +
          "allow attaching and sending in one call.",
      );
    }
    return paths.map((path) => {
      if (!isAbsolute(path)) {
        throw new PreconditionError(
          `"${path}" is not an absolute path. This server has no meaningful working directory, ` +
            "so a relative path cannot be resolved to the file you mean.",
        );
      }
      const source = resolvePath(path);
      if (!existsSync(source)) throw new PreconditionError(`There is no file at ${source}.`);
      if (!statSync(source).isFile()) {
        throw new PreconditionError(`${source} is not a regular file; Mail can only attach files.`);
      }
      return source;
    });
  }

  #withRef(m: Omit<MessageSummary, "ref"> & MessageIdentity): MessageSummary {
    const { id, accountUuid, mailbox, ...rest } = m;
    return { ...rest, ref: encodeRef({ accountUuid, mailbox, id }) };
  }
}
