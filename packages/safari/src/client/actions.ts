import { randomUUID } from "node:crypto";
import { mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";

import { PageCommandTimeoutError, PreconditionError } from "./errors.js";
import type { Upload } from "./uploads.js";

/**
 * The command channel: how a tool asks a page to do something.
 *
 * ## Why this exists at all
 *
 * Reading a page needs one direction — the extension pushes captures and the
 * server reads them. ACTING on a page needs the other, and nothing in the
 * push-only design could carry it.
 *
 * ## Why it is files rather than any of the obvious alternatives
 *
 * `do JavaScript` is the Apple Event that reaches into a page, and this project
 * refuses it: the toggle it needs is global, permanent, unscoped and its state
 * cannot be read, so one click's worth of consent buys every tab forever.
 *
 * `dispatch message to extension` is the Apple Event that could wake the
 * extension instead, and it was MEASURED to be a bad channel independently of
 * that: it accepted an empty dictionary and a bogus extension identifier
 * without complaint and returned nothing, so a message that went nowhere is
 * indistinguishable from one that arrived.
 *
 * `SFSafariApplication.dispatchMessage` from the containing app reports errors
 * properly, but the app cannot reach a running server and would have to sit in
 * the path for every command.
 *
 * What is left needs no Apple Event, no new permission and no app: the appex's
 * own container is readable AND writable by any same-user process — measured in
 * both directions — so the server drops a command in `commands/`, the content
 * script's poll claims it, and the answer comes back in `results/`. The lane is
 * consented per website by Safari itself, which is the property none of the
 * alternatives have.
 *
 * ## What this costs, and what it cannot promise
 *
 * A command waits for the page to poll: about a second on a visible tab, up to
 * ten on a hidden one. That is the floor on every action tool's latency and it
 * is why the timeout is generous.
 *
 * At-most-once, never at-least-once. A command is deleted as it is handed out,
 * so a page that dies mid-click loses it — and the server reports a timeout
 * rather than retrying. A click that MIGHT have landed must never be repeated
 * automatically; that is how one purchase becomes two.
 */

/** One instruction for a page. */
export type Command = {
  id: string;
  action:
    | "elements"
    | "click"
    | "fill"
    | "scroll"
    | "submit"
    | "key"
    | "find"
    | "codes"
    | "read"
    | "netRecord"
    | "netList"
    | "netGet"
    // Answered by the background worker, never by the page; see `cookies.ts`.
    | "cookies"
    | "cookieProbe";
  /**
   * The page this is for. A command with no URL is answered by whichever
   * allowed page polls first, which is only ever right for a question about
   * "the page" — anything that ACTS names one.
   */
  url?: string | undefined;
  /**
   * The page load this is for, taken from `elementId` or, for `netGet`, from a
   * request id (see `pageOfRequest`). The handler gives a
   * command carrying one ONLY to the tab whose content script minted it, and
   * that script refuses any other — see `pageOfElement`.
   */
  page?: string | undefined;
  elementId?: string | undefined;
  /** `fill`: what to type. `find`: what to look for in the page's text. */
  text?: string | undefined;
  /** `fill` on a file field: the files to attach, read by the server (see `uploads.ts`). */
  files?: Upload[] | undefined;
  /**
   * `elements` only: keep what matches, applied in the page before its cap.
   * `query` is matched against labels and link addresses, never a value.
   */
  query?: string | undefined;
  kind?: string | undefined;
  inViewOnly?: boolean | undefined;
  direction?: "up" | "down" | undefined;
  /** `key`: which key, and whether Shift is held. */
  key?: string | undefined;
  shift?: boolean | undefined;
  limit?: number | undefined;
  /** `read` only: which rendering of the page to return. */
  format?: "text" | "html" | undefined;
  /** `read` only: the most characters the page may send back. */
  maxChars?: number | undefined;
  /** `elements` only: how much of each field's value to return. */
  maxValueChars?: number | undefined;
  /**
   * Whether the page may return the value of a one-time-code field.
   *
   * Set from `allowCodes`, never from a tool argument — it is a standing choice
   * the user made in Settings, not something a caller talks its way into. A
   * CREDENTIAL field is withheld whether this is set or not.
   */
  includeCodes?: boolean | undefined;
  // The `net*` fields. They are named after what `network.js` reads, one flat
  // set rather than a nested payload, because that is how every other command
  // here is shaped and the handler forwards the whole object.
  /** `netRecord`: start, stop, clear or report. */
  op?: "start" | "stop" | "clear" | "status" | undefined;
  kinds?: string[] | undefined;
  captureBodies?: boolean | undefined;
  bodyFilter?: string | undefined;
  maxBodyBytes?: number | undefined;
  armMinutes?: number | undefined;
  /** `netRecord`: reload the tab so it records from its first request. */
  reload?: boolean | undefined;
  /** `netList`: which records, and where the cursor stands. */
  filter?: Record<string, unknown> | undefined;
  after?: string | undefined;
  /** `netGet`: which record, which side of it, and which slice of the body. */
  // `requestId`, not `id`: `id` is this command's own, stamped by `runCommand`
  // and used to file the result, so a record id sent under it would be silently
  // replaced by a random UUID.
  requestId?: string | undefined;
  part?: "response" | "request" | undefined;
  headers?: boolean | undefined;
  offset?: number | undefined;
  length?: number | undefined;
  /**
   * `cookies`: the names whose VALUES may come back. Absent for a listing, so
   * a listing carries no value across the channel at all; set to the caller's
   * `names` only for `saveAs`.
   */
  valuesFor?: string[] | undefined;
  /** `cookieProbe`: the one cookie name whose copies, in every store, are described. */
  name?: string | undefined;
  /** Unix seconds. The handler drops an expired command rather than running it. */
  expiresAt: number;
};

export type CommandResult = {
  id: string;
  completedAt: string;
  ok: boolean;
  data?: unknown;
  error?: string;
};

/**
 * An element id as `actions.js` hands one out: its page load's token, then the
 * element's number — `3f9a2c1d-e12`.
 *
 * The token is the fix for a wrong click. Ids used to be `e12` alone, counted
 * from 1 in every tab, and a command found its tab by URL — so with two tabs on
 * one URL, `click e12` from tab A's enumeration could be claimed by tab B and
 * click B's `e12`. Now the id says which page load it came from, the handler
 * routes on that, and the content script refuses one that is not its own.
 */
const ELEMENT_ID = /^([0-9a-f]{8})-e\d+$/;

/** The page token an element id carries, or null when it is not an id at all. */
export const pageOfElement = (elementId: string): string | null =>
  ELEMENT_ID.exec(elementId)?.[1] ?? null;

/**
 * A request id as `network.js` hands one out: the page token, a kind letter
 * (`r` fetch/XHR, `t` resource timing, `c` console) and a number —
 * `3f9a2c1d-r12`. Same token as `pageOfElement`, same reason: it is what lets
 * the handler give the command to the one page load that holds the record.
 */
const REQUEST_ID = /^([0-9a-f]{8})-[rtc]\d+$/;

/** The page token a request id carries, or null when it is not an id at all. */
export const pageOfRequest = (id: string): string | null => REQUEST_ID.exec(id)?.[1] ?? null;

/** `commands/` and `results/` sit beside `pages/` in the appex container. */
export const channelDirectory = (pagesDirectory: string, name: string): string =>
  join(dirname(pagesDirectory), name);

/** The steady wait between looks at `results/` once the fast first looks are spent. */
export const POLL_INTERVAL_MS = 150;

/** The first wait, doubled on each look until it reaches `POLL_INTERVAL_MS`. */
const FIRST_POLL_MS = 20;

/** How long to wait before look `attempt + 1`: 20, 40, 80, then 150 ms from then on. */
export const pollDelay = (attempt: number): number =>
  Math.min(POLL_INTERVAL_MS, FIRST_POLL_MS * 2 ** Math.min(attempt, 8));

const isResult = (v: unknown): v is CommandResult =>
  typeof v === "object" && v !== null && typeof (v as CommandResult).id === "string";

/**
 * Send one command and wait for the page to answer it.
 *
 * The waiting is a poll of a directory rather than anything cleverer, and it
 * matches the other side: the page is polling too, so a watcher would only be
 * waiting more efficiently for something that is not going to arrive sooner.
 */
export const runCommand = async (
  opts: {
    pagesDirectory: string;
    timeoutMs: number;
    /** Injected by tests. Real callers get the wall clock. */
    now?: () => number;
    sleep?: (ms: number) => Promise<void>;
  },
  command: Omit<Command, "id" | "expiresAt">,
): Promise<CommandResult> => {
  const now = opts.now ?? (() => Date.now());
  const sleep =
    opts.sleep ?? ((ms: number) => new Promise<void>((resolve) => setTimeout(resolve, ms)));

  // Hyphens only, because the handler refuses an id that is not alphanumeric —
  // it names a file on the other side and a traversal there would write outside
  // the container.
  const id = randomUUID();
  const commands = channelDirectory(opts.pagesDirectory, "commands");
  const results = channelDirectory(opts.pagesDirectory, "results");

  const deadline = now() + opts.timeoutMs;
  const entry: Command = {
    ...command,
    id,
    // The handler drops a command past its expiry rather than running it. Tied
    // to the same deadline the server gives up on, so a command cannot run
    // after the caller has been told it did not.
    expiresAt: Math.floor(deadline / 1000) + 1,
  };

  const file = join(commands, `${id}.json`);
  // Written aside and renamed in, so the queue never holds a half-written
  // command: the handler reads every `*.json` it finds, and a poll landing
  // between an in-place open and its write used to see a torn file. The
  // staging name has no `.json` extension, so no reader ever picks it up, and
  // `rename(2)` within one directory is atomic.
  const staging = join(commands, `.${id}.tmp`);
  try {
    mkdirSync(commands, { recursive: true, mode: 0o700 });
    writeFileSync(staging, JSON.stringify(entry), { mode: 0o600 });
    renameSync(staging, file);
  } catch (cause) {
    try {
      rmSync(staging, { force: true });
    } catch {
      // `commands` may not even be a directory; the error below says why.
    }
    throw new PreconditionError(
      `Could not reach the Safari extension's command directory at ${commands}. The extension ` +
        `is part of Cupertino.app and Safari only loads it from a notarized copy, so this ` +
        `usually means the app has never run or a locally built copy is installed. ` +
        `(${String(cause)})`,
    );
  }

  const resultFile = join(results, `${id}.json`);
  const collect = (): CommandResult | null => {
    try {
      const parsed: unknown = JSON.parse(readFileSync(resultFile, "utf8"));
      if (isResult(parsed)) {
        // Collected, so remove it. The answer describes a page and there is no
        // reason for it to outlive the call that asked for it.
        rmSync(resultFile, { force: true });
        return parsed;
      }
    } catch {
      // Not there yet, or half-written. Both are "keep waiting".
    }
    return null;
  };

  // Look again soon at first, then settle on the steady interval: a visible
  // tab often answers well inside one steady step, and a flat 150 ms added
  // most of a step to every fast action. Each sleep is clipped to the time
  // left, and the result is read once more AT the deadline, so the wait
  // neither overshoots it nor misses an answer that landed during the last
  // sleep.
  for (let attempt = 0; ; attempt += 1) {
    const result = collect();
    if (result) return result;
    const remaining = deadline - now();
    if (remaining <= 0) break;
    await sleep(Math.min(pollDelay(attempt), remaining));
  }

  // Nobody claimed it, or nobody answered. Take the command back so it cannot
  // run against a page minutes later, long after the caller was told it timed
  // out — the expiry already covers this, and removing the file makes it true
  // immediately rather than at the next poll.
  rmSync(file, { force: true });

  throw new PageCommandTimeoutError(
    `No page answered within ${Math.round(opts.timeoutMs / 1000)}s. The Cupertino extension has ` +
      `to be enabled in Safari AND allowed on this specific website — Safari grants it one site ` +
      `at a time — and the page has to be open. A hidden tab polls once every 10s, so a ` +
      `background tab can legitimately be slower than this. Check with apple_safari_diagnostics.` +
      // The cause a page-addressed command adds, and the likeliest one: the
      // load that minted the id is gone, and no other tab will take it.
      (command.page && command.elementId !== undefined
        ? ` This command could only run on the page load that handed out "${command.elementId}" ` +
          `— no other tab, even on the same URL, will take it. If that tab has reloaded, ` +
          `navigated or closed since apple_safari_page_elements, enumerate again.`
        : ""),
  );
};
