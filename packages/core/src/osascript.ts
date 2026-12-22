/**
 * The only place in this family of servers that spawns a process.
 *
 * ## Why this is shared rather than copied
 *
 * Two of the guarantees below are security invariants, and an invariant that
 * exists in two copies is one refactor away from existing in one:
 *
 *   * `assertStaticScript` is a shell-injection tripwire.
 *   * `createQueue` serialises Apple Events, without which -1712 floods.
 *
 * ## Why this is safe
 *
 * `execFile`, never `exec` — there is no shell, so there is no quoting question
 * to get wrong.
 *
 * More importantly: **no caller input is ever interpolated into script text**.
 * The script is a static constant piped to osascript's stdin (`-`), and every
 * variable value arrives as `argv[0]` — a single JSON string that the script
 * parses. Verified against a live Mail: an account name of
 *
 *     "; do shell script "touch /tmp/pwned"; //
 *
 * arrives at `run(argv)` as inert data and creates no file. A mailbox named
 * after a shell metacharacter is data, not syntax, and there is no code path
 * where that changes.
 *
 * `assertStaticScript` is the tripwire that keeps it that way: a script string
 * containing `${` means someone reached for a template interpolation, which is
 * exactly the mistake this design exists to prevent.
 */

import { execFile } from "node:child_process";

import {
  AppBusyError,
  AppNotRunningError,
  OsascriptTimeoutError,
  PlatformError,
  ProtocolError,
  TccDeniedError,
  type SurfaceContext,
} from "./errors.js";
import { isPassive, type AppOpener } from "./open-app.js";

export type Logger = {
  debug?: (...args: unknown[]) => void;
  warn?: (...args: unknown[]) => void;
  error?: (...args: unknown[]) => void;
};

/** The envelope every JXA script returns. Application failures come back on exit 0. */
export type JxaEnvelope<T> =
  | { ok: true; data: T }
  // Extra keys on `error` are carried through onto the thrown error's details.
  // Messages' send ladder uses this to report which targeting strategies were
  // tried and why each failed, which is the only diagnostic that surface has.
  | { ok: false; error: { code: string; message: string; [key: string]: unknown } };

export type OsascriptRunner = {
  /**
   * Run a static script with one JSON-serialisable parameter object.
   *
   * `call.timeoutMs` replaces the runner's budget for this one call, for the
   * few scripts that wait on the network (Mail fetching an attachment from the
   * server). The queue still serialises it, so other calls wait behind it.
   */
  run: <T>(script: string, params?: unknown, call?: { timeoutMs?: number }) => Promise<T>;
  /**
   * Open the app and wait for it, for a caller that needs it running before it
   * has a script to run. False when this runner does not open apps.
   */
  open?: () => Promise<boolean>;
};

/**
 * The process boundary, as a seam. Tests substitute this so that everything
 * above it — the queue, the static-script tripwire, argv construction and
 * envelope handling — still runs for real; mocking `run` itself would skip
 * exactly the code these guarantees live in.
 */
export type ExecImpl = (
  path: string,
  args: string[],
  script: string,
  timeoutMs: number,
) => Promise<string>;

export type OsascriptOptions = {
  osascriptPath: string;
  timeoutMs: number;
  /** Named in every user-facing error this module can throw. */
  surface: SurfaceContext;
  logger?: Logger | undefined;
  exec?: ExecImpl | undefined;
  /**
   * How to open the app when a script's liveness gate finds it closed. Absent,
   * the script's refusal is the answer. See `createAppOpener`.
   */
  openApp?: AppOpener | undefined;
};

/** What a script answered, or that its gate found the app closed and it did nothing. */
type Attempt<T> = { closed: true } | { closed: false; data: T };

const MAX_BUFFER = 32 * 1024 * 1024;

/**
 * Reject any script that looks like it was built by interpolation. Crude on
 * purpose: the cost of a false positive is renaming a variable, and the cost of
 * a false negative is a shell injection.
 */
export const assertStaticScript = (script: string): void => {
  if (script.includes("${")) {
    throw new PlatformError(
      "Refusing to run a JXA script containing `${`. Scripts must be static constants; " +
        "pass every value through the params object, which arrives as argv[0].",
    );
  }
};

/** Map osascript's trailing `(-NNNN)` error code onto something actionable. */
export const mapOsaError = (stderr: string, timeoutMs: number, surface: SurfaceContext): Error => {
  const code = /\((-\d{3,4})\)\s*$/.exec(stderr.trim())?.[1];
  switch (code) {
    case "-1743":
      return new TccDeniedError(surface);
    case "-600":
    case "-609":
      return new AppNotRunningError(surface);
    case "-1712":
      return new AppBusyError(surface);
    default:
      break;
  }
  const thrown = /execution error:\s*(?:Error:\s*)?(.+?)\s*\(-?\d+\)\s*$/m.exec(stderr.trim())?.[1];
  return new ProtocolError(
    thrown ?? stderr.trim().slice(0, 500) ?? `osascript failed (${timeoutMs}ms budget)`,
  );
};

/**
 * Serialise every invocation. Apple Event dispatch is single-threaded per app:
 * concurrent calls do not finish sooner, they just make -1712 (busy) likelier.
 * Batch within one script instead of parallelising across several.
 */
const createQueue = () => {
  let tail: Promise<unknown> = Promise.resolve();
  return <T>(job: () => Promise<T>): Promise<T> => {
    const next = tail.then(job, job);
    tail = next.catch(() => undefined);
    return next;
  };
};

const defaultExec =
  (surface: SurfaceContext): ExecImpl =>
  (path, args, script, timeoutMs) =>
    new Promise((resolve, reject) => {
      const child = execFile(
        path,
        args,
        {
          timeout: timeoutMs,
          maxBuffer: MAX_BUFFER,
          killSignal: "SIGKILL",
          encoding: "utf8",
          // Inherit nothing. osascript needs no environment, and a minimal one
          // removes any question of PATH or locale influencing the run.
          env: { PATH: "/usr/bin:/bin" },
        },
        (err, stdout, stderr) => {
          if (!err) {
            resolve(stdout);
            return;
          }
          const killed = (err as NodeJS.ErrnoException & { killed?: boolean }).killed;
          if (killed) {
            reject(new OsascriptTimeoutError(timeoutMs, surface));
            return;
          }
          if ((err as NodeJS.ErrnoException).code === "ENOENT") {
            reject(
              new PlatformError(
                `${path} not found. This server only runs on macOS with ${surface.appName} installed.`,
              ),
            );
            return;
          }
          reject(mapOsaError(stderr || String(err.message), timeoutMs, surface));
        },
      );
      child.stdin?.end(script);
    });

export const createOsascriptRunner = (opts: OsascriptOptions): OsascriptRunner => {
  const enqueue = createQueue();
  const exec = opts.exec ?? defaultExec(opts.surface);

  let opening: Promise<void> | null = null;
  const openShared = async (openApp: AppOpener): Promise<void> => {
    const mine = openApp();
    opening = mine;
    try {
      await mine;
    } finally {
      if (opening === mine) opening = null;
    }
  };

  const attempt = async <T>(
    script: string,
    params?: unknown,
    call?: { timeoutMs?: number },
  ): Promise<Attempt<T>> => {
    const args = ["-l", "JavaScript", "-", JSON.stringify(params ?? {})];
    const timeoutMs = call?.timeoutMs ?? opts.timeoutMs;
    const stdout = await enqueue(() => exec(opts.osascriptPath, args, script, timeoutMs));

    let envelope: JxaEnvelope<T>;
    try {
      envelope = JSON.parse(stdout) as JxaEnvelope<T>;
    } catch {
      throw new ProtocolError(`osascript returned non-JSON output: ${stdout.slice(0, 500)}`);
    }

    if (!envelope.ok) {
      // Application-level failures come back on exit 0 so that a non-zero exit
      // unambiguously means infrastructure. Re-inflate them into real errors.
      const { code, message, ...rest } = envelope.error;
      // MAIL_NOT_RUNNING predates the generic name and is still emitted by the
      // Mail prelude; both mean the same thing.
      if (code === "APP_NOT_RUNNING" || code === "MAIL_NOT_RUNNING") {
        return { closed: true };
      }
      if (code === "NOT_AUTHORIZED") throw new TccDeniedError(opts.surface);
      throw new ProtocolError(message, { code, ...rest });
    }

    opts.logger?.debug?.("osascript ok");
    return { closed: false, data: envelope.data };
  };

  const run = async <T>(
    script: string,
    params?: unknown,
    call?: { timeoutMs?: number },
  ): Promise<T> => {
    assertStaticScript(script);
    // An app being opened counts as running from its first moment, so its gate
    // would let this script through to one that cannot answer yet. Its failure
    // is the other call's to report; this one asks for itself.
    if (opening && !isPassive()) await opening.catch(() => undefined);
    let answer = await attempt<T>(script, params, call);
    // Only the gate's own answer is run again. It comes before the script's
    // first Apple Event, so nothing has happened yet; a -600 from osascript can
    // come from the middle of a write, and repeating that could do it twice.
    if (answer.closed && opts.openApp && !isPassive()) {
      await openShared(opts.openApp);
      answer = await attempt<T>(script, params, call);
    }
    if (answer.closed) throw new AppNotRunningError(opts.surface);
    return answer.data;
  };

  const open = async (): Promise<boolean> => {
    if (!opts.openApp || isPassive()) return false;
    await openShared(opts.openApp);
    return true;
  };

  return { run, open };
};

/** Retry a busy failure once. Apps return -1712 while mid-sync and succeed moments later. */
export const withBusyRetry = async <T>(fn: () => Promise<T>, delayMs = 1500): Promise<T> => {
  try {
    return await fn();
  } catch (err) {
    if (!(err instanceof AppBusyError)) throw err;
    await new Promise((r) => setTimeout(r, delayMs));
    return fn();
  }
};
