import { dirname } from "node:path";

import {
  fileIdentity,
  fileTrigger,
  normalizeFilter,
  sameFile,
  type ArrivalSource,
  type FileIdentity,
  type FilterNoun,
  type Watch,
  type WatchRegistry,
  passively,
} from "@mgcrea/mcp-apple-core";
import type { McpServer } from "@modelcontextprotocol/server";
import { z } from "zod";

import { EnvelopeIndex, openIndex } from "../client/envelope.js";
import { PreconditionError } from "../client/errors.js";
import type { AppleMailClient } from "../client/mail.js";
import type { MailAccount } from "../client/mailbox-map.js";
import type { Logger } from "../client/osascript.js";
import {
  isMailRunning as defaultIsMailRunning,
  isUnwatchedMailbox,
  MailArrivalSource,
  type MailArrival,
  type MailboxLookup,
} from "../client/watch.js";
import type { Config } from "../config.js";
import { wrap } from "./util.js";

/**
 * Mail's side of incoming watches: the lazily opened source, the trigger, and the
 * two tools.
 *
 * ## Why the source is lazy
 *
 * `createWatches` needs an `ArrivalSource` when the server is built, but Mail's
 * needs an async setup (open the index, ask Mail for its accounts, build the
 * mailbox map, locate the file), and a server is built far more often than it is
 * used: `serveStdio` makes one per `server/discover` probe and throws it away. So
 * the source handed over is an adapter that delegates to a `MailArrivalSource`
 * built by `ensure()`, and `ensure()` runs on the first `watch` call. A server
 * that never sees one opens nothing.
 *
 * ## What a trigger costs: osascript only when there are rows to judge
 *
 * The registry's source methods are synchronous, but the accounts (whose
 * mailboxes and own addresses the lookup is built from) come from an Apple
 * Event, so a refresh happens on the caller's side: the trigger's `onChange`
 * awaits it and only then ticks. The poll fires every minute whether or not
 * anything arrived, so a refresh on a timer alone would run osascript every
 * minute for as long as a watch lived, and log a line each time while Mail is
 * closed. A refresh therefore runs only when a tick is about to judge rows
 * (`head() > mark`) and either no lookup has loaded yet or the TTL
 * (`mailboxCacheTtlMs`) has passed. An idle poll costs one `MAX(ROWID)` and no
 * Apple Event.
 *
 * A mailbox created since the last refresh is the other reason. Its rowid is not
 * among the mailboxes the lookup was built from, and judging its rows with that
 * lookup would exclude them for good. So the tick runs with the source holding
 * back at the first such row; the service then refreshes once and ticks again.
 * A mailbox that was there at the last refresh and still did not resolve
 * (`local://`, an account the allowlist hides) is not new, and costs nothing.
 *
 * A refresh that fails is logged once until one succeeds, and the tick runs on
 * the last lookup. So is a tick that fails.
 *
 * ## The watch keeps its own handle on the index, and reopens it when replaced
 *
 * A connection reads the inode it opened for as long as it lives. A re-index
 * that writes a new `Envelope Index` and renames it over the old one leaves that
 * connection reading the deleted file: nothing new arrives there and nothing
 * errors. So the service records the file's inode when it opens it, compares on
 * every trigger, and reopens before the tick when it changed, then restarts the
 * registry at the new file's head, so nothing it already holds is reported,
 * whether its renumbered head is below the old mark or past it. The
 * mailbox rowids may be renumbered too, so the lookup is rebuilt from the new
 * file's `mailboxes` table with the accounts already in hand.
 *
 * The handle is the watch's own, not the client's `index()`. Reopening the
 * client's would change what search reads, and could close a handle a search
 * holds across an `await`; a second read-only connection changes nothing for
 * search. The client's index is still opened once at setup, to refuse with its
 * own reason (missing, no permission, immutable only) exactly as search would.
 *
 * ## Mailboxes are per watch
 *
 * `mailboxes` names resolve to Envelope Index rowids through the resolver search
 * uses, and go into the watch's filter as `scope` (as strings). The source stamps
 * each row with its own mailbox rowid and its Gmail label rowids, and core's
 * matching needs a shared key, so two watches on one connection can follow
 * different mailboxes.
 *
 * ## Serving events instead
 *
 * The Events extension reads through a service of its own, built with
 * `mode: "events"` and never bound to a registry. It differs in three ways,
 * because an events scan runs from core's poll and stream handlers rather than
 * from `onTrigger`, and there is no registry `mark` to say whether rows wait:
 *
 * - The source always holds back at a row in a mailbox the lookup has never
 *   seen, for a poll as for a stream, so such a row is neither delivered nor
 *   passed over. Core's tick runs its scan after `onTrigger` would have cleared
 *   the hold, so the hold has to be the source's own.
 * - `ensure`, which core runs before every poll and every tick, refreshes the
 *   lookup when the last scan held back (whatever the TTL: the held row is
 *   judged by the next poll or tick, with a fresh lookup) or when the index's
 *   head has moved past the last head it saw and the TTL has passed. An idle
 *   subscription then costs no Apple Event however long it lives, and a poll
 *   every ten seconds costs no more than a watch. Until a lookup has loaded at
 *   all, it asks on every `ensure`, as a watch's setup would, since nothing can
 *   be judged without one; and the head it saw only counts once a refresh it
 *   needed has worked.
 * - A row is held back once. After the refresh it caused, the rows of that
 *   mailbox up to the held one are judged whether or not the index now lists
 *   the mailbox (a row can name a mailbox with no `mailboxes` row at all), and
 *   excluded if they still do not resolve, as a watch tick's second pass does;
 *   otherwise such a row would stop every scan, and cost a refresh on every
 *   poll, for good. A later row of the mailbox is held again while the lookup
 *   does not know it, so mail that lands once the mailbox is real is refreshed
 *   for and delivered. A reopened index starts the record afresh, since its
 *   rowids do.
 * - The trigger calls core's `onChange` directly: core's tick runs `ensure`.
 */

const immutableReason = (noun: FilterNoun): string =>
  "The Envelope Index only opened in immutable mode, which cannot see Mail's WAL, so the " +
  `newest mail is exactly what a ${noun} would miss. Grant Full Disk Access so the index ` +
  "opens read-only (or leave APPLE_MAIL_INDEX_MODE on auto), then try again.";

/**
 * What one watch may follow, in mailboxes. A name can match a mailbox in every
 * account ("INBOX"), and core caps a filter's scope keys at 50; this keeps the
 * refusal in the tool's own terms.
 */
const MAX_WATCHED_MAILBOXES = 50;

export type MailWatchServiceOptions = {
  client: AppleMailClient;
  config: Pick<Config, "mailboxCacheTtlMs">;
  logger?: Logger | undefined;
  /** Injected by tests; the default asks `pgrep`. */
  isMailRunning?: (() => Promise<boolean>) | undefined;
  now?: (() => number) | undefined;
  /**
   * Who reads through the service: watches (the default), or the Events
   * extension (see "Serving events instead"). A refusal names what the client
   * asked for, a watch or a subscription, so an events client never reads about
   * watches.
   */
  mode?: "watch" | "events" | undefined;
};

export class MailWatchService {
  readonly #client: AppleMailClient;
  readonly #ttlMs: number;
  readonly #logger: Logger | undefined;
  readonly #isMailRunning: () => Promise<boolean>;
  readonly #now: () => number;
  readonly #events: boolean;
  readonly #noun: FilterNoun;

  #registry: WatchRegistry<MailArrival> | undefined;
  /** The watch's own handle on the index, never the client's. */
  #index: EnvelopeIndex | undefined;
  #path: string | undefined;
  #identity: FileIdentity | null = null;
  #inner: MailArrivalSource | undefined;
  /** From the last refresh that succeeded; undefined until one has. */
  #accounts: MailAccount[] | undefined;
  #dir: string | undefined;
  #init: Promise<void> | undefined;
  #refreshing: Promise<void> | undefined;
  #refreshedAt = 0;
  /** Events only: the index's head at the last `ensure`, so a refresh waits for new rows. */
  #seenHead = 0;
  /**
   * Events only: mailbox rowid to the last of its rows a scan held back at and
   * a refresh was asked for. Those rows are not held again; later ones are.
   */
  readonly #heldThrough = new Map<number, number>();
  /** Whether the last refresh failed, so a failure that persists is logged once. */
  #refreshFailing = false;
  #tickFailing = false;
  #reopenFailing = false;

  /**
   * Whether a refresh has ever succeeded. Until then the lookup is the empty one
   * seeded for a watch set while Mail was closed, and scanning with it would mark
   * every row excluded and move the cursor past arrivals that were never judged.
   */
  get #loaded(): boolean {
    return this.#accounts !== undefined;
  }

  /** True while `onTrigger` ticks, so `source.since` can tell a tick from a read. */
  #ticking = false;

  /** What `createWatches` is given. Delegates to the source `ensure()` builds. */
  readonly source: ArrivalSource<MailArrival> = {
    head: () => this.#ready().head(),
    // Nothing is scanned before the first real lookup: no rows, so the cursor
    // stays where it was and a read or tick later sees these rows properly.
    since: (after, limit) => {
      if (!this.#loaded) return [];
      const inner = this.#ready();
      if (this.#ticking || this.#events) return inner.since(after, limit);
      // A read, which a client may make before the trigger that refreshes the
      // lookup has run. It holds back at a row in a mailbox created since, as a
      // tick's first pass does, so the cursor it returns stays below that row:
      // judged with this lookup the row would be excluded, and a client
      // resuming from the cursor would never see it. The hold is the read's
      // own and is dropped, so `onTrigger` does not take it for its tick's.
      inner.holdNewMailboxes = true;
      try {
        return inner.since(after, limit);
      } finally {
        inner.holdNewMailboxes = false;
        inner.takeHeld();
      }
    },
  };

  constructor(opts: MailWatchServiceOptions) {
    this.#client = opts.client;
    this.#ttlMs = opts.config.mailboxCacheTtlMs;
    this.#logger = opts.logger;
    this.#isMailRunning = opts.isMailRunning ?? (() => defaultIsMailRunning());
    this.#now = opts.now ?? Date.now;
    this.#events = opts.mode === "events";
    this.#noun = this.#events ? "subscription" : "watch";
  }

  /** How many watches this connection holds. */
  get count(): number {
    return this.#registry?.size ?? 0;
  }

  /** Called once, by `createServer`, after `createWatches` returns. */
  bind(registry: WatchRegistry<MailArrival>): void {
    this.#registry = registry;
  }

  #ready(): MailArrivalSource {
    if (!this.#inner) throw new Error("The mail watch source was used before it was set up.");
    return this.#inner;
  }

  /**
   * Open the index and build the source, once. Idempotent and concurrency-safe:
   * two simultaneous `watch` calls share the promise.
   *
   * A failure is not kept, so a later call runs setup again. What that recovers
   * is a failed refresh; an index that would not open stays unopenable, because
   * `client.index()` memoizes its own failure and answers the same thing again.
   *
   * A stale lookup is refreshed on the way out, since a `watch` call is not an
   * idle poll, and a refresh that fails is tolerated exactly as `onTrigger`
   * tolerates it: the watch is still usable on the last lookup, so a later
   * `watch` call must not fail for want of one.
   *
   * In events mode the refresh follows the events rule instead (see "Serving
   * events instead"), since core runs this before every poll and every tick.
   */
  ensure(): Promise<void> {
    this.#init ??= this.#setUp().catch((err: unknown) => {
      this.#init = undefined;
      throw err;
    });
    return this.#init.then(async () => {
      this.#reopenIfReplaced();
      if (this.#events) await this.#catchUp();
      else if (this.#stale()) await this.#refreshSoftly();
    });
  }

  /**
   * Events' refresh: now for a scan that held back, and on every call until a
   * lookup has loaded; else only once rows have arrived since the last call
   * and the TTL has passed. The head counts as seen only when no refresh was
   * needed or the refresh worked. Never throws.
   */
  async #catchUp(): Promise<void> {
    const inner = this.#ready();
    const head = inner.head();
    const held = inner.takeHeld();
    if (held !== null) {
      // Held once: whatever the refresh says, the next scan judges the row, and
      // excludes it if it still does not resolve, as a watch tick's second
      // pass does. A later row of the mailbox can still be held.
      this.#heldThrough.set(
        held.mailbox,
        Math.max(held.rowid, this.#heldThrough.get(held.mailbox) ?? 0),
      );
      if (await this.#refreshSoftly()) this.#seenHead = head;
      else this.#rebuild();
    } else if (!this.#loaded || (head > this.#seenHead && this.#stale())) {
      if (await this.#refreshSoftly()) this.#seenHead = head;
    } else {
      this.#seenHead = head;
    }
  }

  async #setUp(): Promise<void> {
    // The client's own open, for its reason when it fails: the watch then reads
    // through a handle of its own (see "keeps its own handle" above).
    const shared = await this.#client.index();
    if (!shared) {
      throw new PreconditionError(
        `The Envelope Index cannot be read, so there is nothing to ${
          this.#noun === "watch" ? "watch" : "read events from"
        }: ${this.#client.indexError ?? "reason unknown"}`,
      );
    }
    // `immutable` is WAL-blind, and the WAL is where the newest mail is.
    if (shared.mode === "immutable") throw new PreconditionError(immutableReason(this.#noun));

    const located = await this.#client.locate();
    if (!located.envelopeIndexPath) {
      throw new PreconditionError(located.reason ?? "The Envelope Index was not located.");
    }
    this.#open(located.envelopeIndexPath);
    try {
      await this.#refresh();
    } catch (err) {
      // Asking Mail for its accounts needs Mail running, and a watch is allowed
      // to be set before it is: `watch` then says so in its `note`. Start with an
      // empty lookup and nothing loaded, so the first trigger with rows refreshes.
      // Any other failure with Mail running is a real one and is not hidden.
      if (await this.#isMailRunning()) throw err;
      this.#logger?.warn?.("watch: Mail is not running, starting with an empty mailbox map", err);
      this.#refreshFailing = true;
    }
    this.#dir = dirname(located.envelopeIndexPath);
    this.#seenHead = this.#ready().head();
  }

  /** Open (or reopen) the watch's own handle, and only then let go of the old one. */
  #open(path: string): void {
    // Read before the open: a replacement between the two is then seen as one
    // on the next trigger, rather than missed for good.
    const identity = fileIdentity(path);
    const index = new EnvelopeIndex(openIndex(path, this.#client.config.indexMode, this.#logger));
    if (index.mode === "immutable") {
      index.close();
      throw new PreconditionError(immutableReason(this.#noun));
    }
    const old = this.#index;
    this.#index = index;
    this.#path = path;
    this.#identity = identity;
    // A new file's rowids start again, so what was held in the old one says nothing.
    this.#heldThrough.clear();
    this.#rebuild();
    old?.close();
  }

  /**
   * Reopen when `Envelope Index` is now a different file. A path that cannot be
   * read is a replacement in progress, so it is left for the next trigger. A
   * reopen that fails keeps the old handle and is logged once until one works.
   */
  #reopenIfReplaced(): void {
    if (!this.#path) return;
    const now = fileIdentity(this.#path);
    if (now === null || (this.#identity !== null && sameFile(now, this.#identity))) return;
    try {
      this.#open(this.#path);
      this.#reopenFailing = false;
      // Its rowids start again, whether below the old mark or past it.
      this.#registry?.restart();
    } catch (err) {
      if (!this.#reopenFailing) {
        this.#logger?.warn?.(
          "watch: the Envelope Index was replaced and could not be reopened",
          err,
        );
      }
      this.#reopenFailing = true;
    }
  }

  /** Ask Mail for its accounts, then rebuild the lookup from them. */
  async #refresh(): Promise<void> {
    // Forced: the point of a refresh is Mail's answer now, not the client's cache.
    // Passive: this runs behind polls and triggers, and a watch must not bring
    // back a Mail the person quit.
    this.#accounts = await passively(() => this.#client.accounts(true));
    this.#refreshedAt = this.#now();
    this.#rebuild();
  }

  /**
   * The lookup and the source, from the accounts in hand and the index's own
   * `mailboxes` table. No Apple Event: it runs after a refresh and after a reopen.
   */
  #rebuild(): void {
    const index = this.#index;
    if (!index) return;
    const accounts = this.#accounts ?? [];
    const map = new Map<number, { accountUuid: string; mailbox: string }>();
    const known = new Set<number>();
    for (const row of index.mailboxes()) {
      known.add(row.rowid);
      const resolved = this.#client.mailboxes.resolveIndexUrlIn(accounts, row.url);
      if (resolved)
        map.set(row.rowid, { accountUuid: resolved.account.id, mailbox: resolved.mailbox });
    }
    const lookup: MailboxLookup = (rowid) => map.get(rowid) ?? null;
    this.#inner = new MailArrivalSource({
      index,
      ownAddresses: accounts.flatMap((a) => a.emailAddresses),
      lookup,
      knownMailboxes: known,
      // A snapshot, not the live map: a source keeps holding while the refresh a
      // hold asked for is in flight, so a concurrent poll or tick scanning it
      // cannot judge the held rows with the old lookup. The rebuild after that
      // refresh, or after it fails, takes the updated record.
      heldThrough: new Map(this.#heldThrough),
    });
    // Events scan outside `onTrigger`, so their source holds back on its own.
    this.#inner.holdNewMailboxes = this.#events;
  }

  #stale(): boolean {
    return !this.#loaded || this.#now() - this.#refreshedAt >= this.#ttlMs;
  }

  /**
   * Refresh, sharing one in flight. Never throws: a failure is logged once until
   * a refresh succeeds, and the answer says whether this one did.
   */
  async #refreshSoftly(): Promise<boolean> {
    this.#refreshing ??= this.#refresh().finally(() => {
      this.#refreshing = undefined;
    });
    try {
      await this.#refreshing;
      this.#refreshFailing = false;
      return true;
    } catch (err) {
      if (!this.#refreshFailing) {
        this.#logger?.warn?.("watch: could not refresh the mailbox map, using the last one", err);
      }
      this.#refreshFailing = true;
      return false;
    }
  }

  /**
   * The trigger's callback: reopen a replaced index, refresh if rows are waiting
   * and the lookup is stale, then tick, and refresh once more and tick again if
   * the scan held back at a mailbox it has never seen.
   *
   * Before any lookup has loaded there is none to fall back on (Mail may be
   * launching, and has written the index before it can answer for its
   * accounts), so a failed first refresh skips the tick and the next trigger or
   * the poll tries again.
   */
  async onTrigger(tick: () => void): Promise<void> {
    this.#reopenIfReplaced();
    const waiting = this.#ready().head() > (this.#registry?.mark ?? 0);
    if (waiting && this.#stale() && !(await this.#refreshSoftly()) && !this.#loaded) return;

    const inner = this.#ready();
    inner.holdNewMailboxes = true;
    this.#ticking = true;
    try {
      tick();
    } finally {
      inner.holdNewMailboxes = false;
      this.#ticking = false;
    }
    const held = inner.takeHeld();
    if (held === null) return;
    // Held once: whatever the refresh says, the row has been asked about, so a
    // read judges it from now on, as the second tick below does, rather than
    // holding below it for as long as Mail cannot answer. A later row of the
    // mailbox can still be held.
    this.#heldThrough.set(
      held.mailbox,
      Math.max(held.rowid, this.#heldThrough.get(held.mailbox) ?? 0),
    );
    // Refreshed or not, tick again with nothing held: a mailbox still unknown
    // after asking is excluded, as it would have been before.
    if (!(await this.#refreshSoftly())) this.#rebuild();
    this.#ticking = true;
    try {
      tick();
    } finally {
      this.#ticking = false;
    }
  }

  /**
   * What the file trigger runs. `onTrigger` is async and the trigger's own
   * log-once guard only sees what throws synchronously, so this one applies the
   * same rule: a failing tick is logged once until a tick succeeds.
   */
  runTrigger(tick: () => void): Promise<void> {
    return this.onTrigger(tick).then(
      () => {
        this.#tickFailing = false;
      },
      (err: unknown) => {
        if (!this.#tickFailing) this.#logger?.warn?.("watch: tick failed", err);
        this.#tickFailing = true;
      },
    );
  }

  /**
   * What `createWatches` is given as `startTrigger`. Reads the directory now, not
   * at construction. In events mode `onChange` is core's, whose tick runs
   * `ensure` itself, so it is called as it is.
   */
  startTrigger = (onChange: () => void): { stop(): void } => {
    if (!this.#dir) throw new Error("A watch trigger was started before the index was located.");
    return fileTrigger({
      dir: this.#dir,
      names: ["Envelope Index", "Envelope Index-wal"],
      ...(this.#logger ? { logger: this.#logger } : {}),
    })(
      this.#events
        ? onChange
        : () => {
            void this.runTrigger(onChange);
          },
    );
  };

  /** Close the watch's own handle. Called when the connection ends. */
  close(): void {
    this.#index?.close();
    this.#index = undefined;
    this.#inner = undefined;
    this.#path = undefined;
    this.#init = undefined;
  }

  remove(id: string): boolean {
    return this.#registry?.remove(id) ?? false;
  }

  /** The file identity of the index the watch reads now, or null when it is unknown or unreadable. */
  identity(): FileIdentity | null {
    return this.#identity;
  }

  /**
   * Resolve mailbox names to scope keys (Envelope Index rowids, as strings).
   * Empty for no names. Refuses with a `PreconditionError` for a name that can
   * never fire, for names when Mail is not running, for a name that matches no
   * mailbox, and for more mailboxes than a watch can follow. `running` is for a
   * caller that has already asked. A refusal says "subscription" in events mode.
   */
  async resolveMailboxScope(mailboxes: string[], running?: boolean): Promise<string[]> {
    const noun = this.#noun;
    if (mailboxes.length === 0) {
      await this.ensure();
      return [];
    }
    if (!(running ?? (await this.#isMailRunning()))) throw this.#mailboxesNeedMail();
    this.#refuseUnwatched(mailboxes);
    await this.ensure();
    const rowids = await this.#client.mailboxRowidsFor(mailboxes);
    if (rowids.length > MAX_WATCHED_MAILBOXES) {
      throw new PreconditionError(
        `Those names cover ${rowids.length} mailboxes across the accounts, more than a ${noun} can ` +
          `follow (${MAX_WATCHED_MAILBOXES}). Name fewer mailboxes.`,
      );
    }
    return rowids.map(String);
  }

  /** The source excludes these for every watch, so a watch on one would never fire. */
  #refuseUnwatched(mailboxes: string[]): void {
    const noun = this.#noun;
    for (const name of mailboxes) {
      if (isUnwatchedMailbox(`imap://x/${name}`)) {
        throw new PreconditionError(
          `"${name}" is never ${noun === "watch" ? "watched" : "followed"}: Sent, Drafts, Junk ` +
            `and Trash are excluded, so a ${noun} on it could never fire.`,
        );
      }
    }
  }

  /**
   * The refusal `resolveMailboxScope` makes for mailbox names while Mail is not
   * running, made on its own: for a caller that has to tell it (the server's
   * state) from the client's own mistakes, and then passes `running: true` on.
   */
  async requireRunningFor(mailboxes: string[]): Promise<void> {
    if (mailboxes.length > 0 && !(await this.#isMailRunning())) throw this.#mailboxesNeedMail();
  }

  #mailboxesNeedMail(): PreconditionError {
    return new PreconditionError(
      "Mailbox names cannot be resolved until Mail is running: Mail is what says which " +
        `mailboxes an account has. Open Mail and try again, or ${
          this.#noun === "watch" ? "watch" : "subscribe"
        } without \`mailboxes\`.`,
    );
  }

  /** Resolve `mailboxes` to scope keys and register the watch. */
  async add(
    filter: ReturnType<typeof normalizeFilter>,
    mailboxes: string[] | undefined,
  ): Promise<{ watch: Watch; running: boolean }> {
    const registry = this.#registry;
    if (!registry) throw new Error("Mail watches are not bound to a registry.");
    let running = await this.#isMailRunning();
    // Setting a watch by mailbox name is a request for Mail. An event
    // subscription is not opened for (`requireRunningFor`): its arguments are
    // parsed on every poll, so it would keep bringing Mail back.
    if (!running && mailboxes && mailboxes.length > 0) {
      // What can be refused without Mail is, before opening it for nothing.
      this.#refuseUnwatched(mailboxes);
      await this.ensure();
      running = (await this.#client.runner.open?.()) ?? false;
    }
    const scope = await this.resolveMailboxScope(mailboxes ?? [], running);
    const watch = registry.add(normalizeFilter({ ...filter, scope }));
    return { watch, running };
  }
}

export const registerWatchTools = (server: McpServer, service: MailWatchService): void => {
  server.registerTool(
    "apple_mail_watch",
    {
      description:
        "Watch for new mail from chosen senders. Give `from` (exact addresses) and/or `domains` " +
        "(matches the domain and its subdomains); a sender is required, there is no watch on all " +
        "mail. Returns a handle and its `uri`. Read the uri to see what arrived since the watch began " +
        "(or since `after`): a host that subscribes is told when to read it, but many never do, so " +
        "check it yourself rather than promising the user a notification. Envelope only, so fetch " +
        "a body with apple_mail_get_message. The watch lasts as long as " +
        "this connection. Sent, Drafts, Junk and Trash and your own addresses never match. " +
        "Needs Full Disk Access, and Mail has to be running for mail to arrive.",
      inputSchema: z.object({
        from: z
          .array(z.string().min(1))
          .optional()
          .describe("Exact sender addresses, case-insensitive."),
        domains: z
          .array(z.string().min(1))
          .optional()
          .describe("Sender domains, e.g. acme.com. Matches @acme.com and any subdomain."),
        mailboxes: z
          .array(z.string().min(1))
          .max(20)
          .optional()
          .describe(
            "Only mail in these mailboxes, named as in apple_mail_list_mailboxes. Omit for every " +
              "mailbox except Sent, Drafts, Junk and Trash.",
          ),
      }),
      annotations: { readOnlyHint: true },
    },
    async ({ from, domains, mailboxes }) =>
      wrap(async () => {
        const filter = normalizeFilter({
          ...(from ? { from } : {}),
          ...(domains ? { domains } : {}),
        });
        const { watch, running } = await service.add(filter, mailboxes);
        return {
          watch: watch.id,
          uri: watch.uri,
          filter: {
            from: watch.filter.from,
            domains: watch.filter.domains,
            mailboxes: mailboxes && mailboxes.length > 0 ? mailboxes : "default",
          },
          cursor: watch.createdAt,
          ...(running
            ? {}
            : {
                note:
                  "Mail is not running. Mail has to be running for mail to arrive: the index only " +
                  "changes while Mail fetches, so nothing will match until it is open.",
              }),
        };
      }),
  );

  server.registerTool(
    "apple_mail_unwatch",
    {
      description:
        "Stop a watch made by apple_mail_watch, by its `watch` id. Returns whether one was " +
        "removed. Watches also end on their own when the connection closes, so this is only " +
        "needed to free one of the ten a connection may hold.",
      inputSchema: z.object({
        watch: z.string().min(1).describe("The `watch` id from apple_mail_watch."),
      }),
      annotations: { readOnlyHint: true },
    },
    async ({ watch }) => wrap(async () => ({ removed: service.remove(watch) })),
  );
};
