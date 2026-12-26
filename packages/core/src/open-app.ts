/**
 * Opening the app a tool needs, behind whatever the person is doing.
 *
 * Read scripts gate on the app running, because an Apple Event sent to a closed
 * app launches it in front. That gate stays. What this adds is what happens
 * next: instead of refusing, the runner opens the app with `open -g`, waits
 * until it has finished launching, and runs the script again.
 *
 * Nothing here decides WHEN an app is worth opening. A caller whose answer is
 * optional (diagnostics, a background refresh, a lookup with a fallback) says so
 * with `passively`, and everything it awaits then fails as it always did.
 */

import { AsyncLocalStorage } from "node:async_hooks";
import { execFile } from "node:child_process";

import { AppNotRunningError, type SurfaceContext } from "./errors.js";
import type { Logger } from "./osascript.js";

const passive = new AsyncLocalStorage<true>();

/** Run `fn` so that nothing it awaits opens an app. */
export const passively = <T>(fn: () => T): T => passive.run(true, fn);

/** Whether this call was made under `passively`. */
export const isPassive = (): boolean => passive.getStore() === true;

/** How long an app is given to finish launching. Short of a client's own 30 s. */
export const OPEN_READY_MS = 20_000;
/** How long after a failed opening before it is tried again. */
export const OPEN_COOLDOWN_MS = 60_000;
const POLL_MS = 250;

/**
 * What a server logs once it has opened its app, followed by the bundle id.
 * Cupertino reads it off stderr to say so on screen (`VisibleTools.reportsOpening`):
 * a tool's name cannot tell it, since most reads never open anything.
 */
export const OPENED_APP_LOG = "opened-app:";

export type AppState = "closed" | "starting" | "ready";

export type AppOpenerOptions = {
  bundleId: string;
  surface: SurfaceContext;
  osascriptPath: string;
  logger?: Logger | undefined;
  /** The process boundary, injected so no test ever opens an application. */
  open?: ((bundleId: string) => Promise<void>) | undefined;
  state?: ((bundleId: string) => Promise<AppState>) | undefined;
  /** Monotonic milliseconds. */
  now?: (() => number) | undefined;
  sleep?: ((ms: number) => Promise<void>) | undefined;
};

/** Resolves once the app is ready to be asked; throws `AppNotRunningError` when it is not. */
export type AppOpener = () => Promise<void>;

/** Asks LaunchServices' list, never the app: no Apple Event, no prompt, no launch. */
const STATE_SCRIPT = `
ObjC.import("AppKit");
function run(argv) {
  var apps = $.NSRunningApplication.runningApplicationsWithBundleIdentifier(argv[0]);
  if (!(apps.count > 0)) return "closed";
  return apps.objectAtIndex(0).finishedLaunching ? "ready" : "starting";
}
`;

const reasonOf = (err: unknown): string => (err instanceof Error ? err.message : String(err));

const run = (cmd: string, args: string[], timeoutMs: number, stdin?: string): Promise<string> =>
  new Promise((resolve, reject) => {
    // Bounded, because a wedged LaunchServices would otherwise hold the call forever.
    const child = execFile(cmd, args, { timeout: timeoutMs }, (err, stdout, stderr) => {
      if (err) reject(new Error(stderr.trim() || err.message));
      else resolve(stdout.trim());
    });
    child.stdin?.end(stdin);
  });

export const createAppOpener = (opts: AppOpenerOptions): AppOpener => {
  const { bundleId, surface } = opts;
  const open =
    opts.open ??
    (async (id: string) => {
      // `-g`: the app stays behind the one the person is using.
      await run("/usr/bin/open", ["-g", "-b", id], 10_000);
    });
  const state =
    opts.state ??
    (async (id: string) =>
      (await run(
        opts.osascriptPath,
        ["-l", "JavaScript", "-", id],
        5_000,
        STATE_SCRIPT,
      )) as AppState);
  const now = opts.now ?? (() => performance.now());
  const sleep = opts.sleep ?? ((ms: number) => new Promise<void>((r) => setTimeout(r, ms)));

  let inflight: Promise<void> | null = null;
  let failedAt: number | null = null;

  const fail = (reason: string): never => {
    failedAt = now();
    throw new AppNotRunningError(surface, reason);
  };

  const bringUp = async (): Promise<void> => {
    // Asked first: `open` on an app that is already up is a reopen, which can
    // put a window on screen. Somebody may have opened it since the refusal.
    let current: AppState = "closed";
    try {
      current = await state(bundleId);
    } catch (err) {
      // Nothing was opened, so nothing failed to open: no cooldown, and the next call looks again.
      throw new AppNotRunningError(
        surface,
        `Whether it is open could not be read: ${reasonOf(err)}.`,
      );
    }
    const deadline = now() + OPEN_READY_MS;
    let opened = false;
    if (current === "closed") {
      if (failedAt !== null) {
        const left = failedAt + OPEN_COOLDOWN_MS - now();
        if (left > 0) {
          throw new AppNotRunningError(
            surface,
            `Opening it failed less than a minute ago, so it is not tried again for another ` +
              `${Math.ceil(left / 1000)}s.`,
          );
        }
      }
      try {
        await open(bundleId);
      } catch (err) {
        fail(`It could not be opened: ${reasonOf(err)}.`);
      }
      opened = true;
    }
    let announced = false;
    while (current !== "ready") {
      if (now() >= deadline) {
        fail(`It was opened and had not finished starting after ${OPEN_READY_MS / 1000}s.`);
      }
      // A probe that fails while the app starts says nothing about the app: a
      // busy Mac is slow to answer both, so it is asked again until the deadline.
      const next = await state(bundleId).catch(() => null);
      if (next) current = next;
      // Said once it is seen running, so an `open` that started nothing is not
      // announced as an app that opened.
      if (opened && !announced && current !== "closed") {
        opts.logger?.warn?.(`${OPENED_APP_LOG} ${bundleId}`);
        announced = true;
      }
      if (current !== "ready") await sleep(POLL_MS);
    }
    failedAt = null;
  };

  // Concurrent calls wait on one opening.
  return () => {
    inflight ??= bringUp().finally(() => {
      inflight = null;
    });
    return inflight;
  };
};
