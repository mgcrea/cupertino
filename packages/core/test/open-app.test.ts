import { describe, expect, it, vi } from "vitest";

import { AppNotRunningError, type SurfaceContext } from "../src/errors.js";
import {
  createAppOpener,
  isPassive,
  OPEN_COOLDOWN_MS,
  OPEN_READY_MS,
  passively,
  type AppState,
} from "../src/open-app.js";
import { createOsascriptRunner } from "../src/osascript.js";

const SURFACE: SurfaceContext = { appName: "TestApp", envPrefix: "TEST_APP" };
const SCRIPT = `function run(argv) { return ""; }`;

/** An app that takes `startsIn` ms to finish launching, on a clock that only `sleep` moves. */
const fakeApp = (opts: { startsIn?: number; running?: boolean; openFails?: string } = {}) => {
  let clock = 0;
  let openedAt: number | null = opts.running ? Number.NEGATIVE_INFINITY : null;
  const app = {
    fails: opts.openFails,
    quit: () => {
      openedAt = null;
    },
    advance: (ms: number) => {
      clock += ms;
    },
    state: (): AppState => {
      if (openedAt === null) return "closed";
      return clock - openedAt >= (opts.startsIn ?? 0) ? "ready" : "starting";
    },
    open: vi.fn(async (_bundleId: string) => {
      if (app.fails) throw new Error(app.fails);
      openedAt = clock;
    }),
    warn: vi.fn(),
    opener: undefined as unknown as () => Promise<void>,
  };
  app.opener = createAppOpener({
    bundleId: "com.example.test",
    surface: SURFACE,
    osascriptPath: "/nonexistent",
    logger: { warn: app.warn },
    open: app.open,
    state: async () => app.state(),
    now: () => clock,
    sleep: async (ms) => {
      clock += ms;
    },
  });
  return app;
};

describe("createAppOpener", () => {
  it("opens a closed app, says so, and waits until it has finished launching", async () => {
    const app = fakeApp({ startsIn: 3_000 });
    await app.opener();
    expect(app.open).toHaveBeenCalledExactlyOnceWith("com.example.test");
    expect(app.state()).toBe("ready");
    // Byte for byte what Cupertino's VisibleTools.reportsOpening looks for.
    expect(app.warn).toHaveBeenCalledExactlyOnceWith("opened-app: com.example.test");
  });

  it("opens nothing when the app is already up, since that would reopen a window", async () => {
    const app = fakeApp({ running: true });
    await app.opener();
    expect(app.open).not.toHaveBeenCalled();
    expect(app.warn).not.toHaveBeenCalled();
  });

  it("shares one opening between concurrent calls", async () => {
    const app = fakeApp({ startsIn: 1_000 });
    await Promise.all([app.opener(), app.opener(), app.opener()]);
    expect(app.open).toHaveBeenCalledTimes(1);
  });

  it("gives up on an app that never finishes starting", async () => {
    const app = fakeApp({ startsIn: OPEN_READY_MS * 10 });
    await expect(app.opener()).rejects.toThrow(/had not finished starting after 20s/);
  });

  it("keeps waiting when a look at the starting app fails, and says nothing until it is seen", async () => {
    const answers: (AppState | Error)[] = ["closed", new Error("timed out"), "closed", "starting"];
    const log: string[] = [];
    const opener = createAppOpener({
      bundleId: "com.example.test",
      surface: SURFACE,
      osascriptPath: "/nonexistent",
      logger: { warn: () => log.push("said") },
      open: async () => void log.push("open"),
      state: async () => {
        const next = answers.shift() ?? "ready";
        log.push(next instanceof Error ? "error" : next);
        if (next instanceof Error) throw next;
        return next;
      },
      now: () => 0,
      sleep: async () => undefined,
    });
    await opener();
    expect(log).toEqual(["closed", "open", "error", "closed", "starting", "said", "ready"]);
  });

  it("announces nothing when the open was accepted and no app came up", async () => {
    let clock = 0;
    const warn = vi.fn();
    const opener = createAppOpener({
      bundleId: "com.example.test",
      surface: SURFACE,
      osascriptPath: "/nonexistent",
      logger: { warn },
      open: async () => undefined,
      state: async () => "closed",
      now: () => clock,
      sleep: async (ms) => void (clock += ms),
    });
    await expect(opener()).rejects.toBeInstanceOf(AppNotRunningError);
    expect(warn).not.toHaveBeenCalled();
    await expect(opener()).rejects.toThrow(/not tried again/);
  });

  it("does not try a failed opening again until the cooldown is over", async () => {
    const app = fakeApp({ openFails: "Unable to find application" });
    await expect(app.opener()).rejects.toThrow(/could not be opened: Unable to find application/);
    await expect(app.opener()).rejects.toThrow(/not tried again for another 60s/);
    await expect(app.opener()).rejects.toBeInstanceOf(AppNotRunningError);
    expect(app.open).toHaveBeenCalledTimes(1);

    app.fails = undefined;
    app.advance(OPEN_COOLDOWN_MS);
    await app.opener();
    expect(app.open).toHaveBeenCalledTimes(2);
  });

  it("starts no cooldown when it could not even look, since nothing was opened", async () => {
    const app = fakeApp();
    const look = app.state;
    app.state = () => {
      throw new Error("osascript timed out");
    };
    await expect(app.opener()).rejects.toThrow("osascript timed out");
    expect(app.open).not.toHaveBeenCalled();
    app.state = look;
    await app.opener();
    expect(app.open).toHaveBeenCalledTimes(1);
  });

  it("opens it again after a good opening and a quit, with no cooldown", async () => {
    const app = fakeApp();
    await app.opener();
    app.quit();
    await app.opener();
    expect(app.open).toHaveBeenCalledTimes(2);
  });
});

/** A runner whose script finds `app` closed or not, exactly as a liveness gate does. */
const runnerFor = (app: ReturnType<typeof fakeApp>, opens = true) => {
  const exec = vi.fn(async () =>
    app.state() === "closed"
      ? JSON.stringify({ ok: false, error: { code: "APP_NOT_RUNNING", message: "x" } })
      : JSON.stringify({ ok: true, data: 7 }),
  );
  const runner = createOsascriptRunner({
    osascriptPath: "/usr/bin/osascript",
    timeoutMs: 1_000,
    surface: SURFACE,
    exec,
    openApp: opens ? app.opener : undefined,
  });
  return { runner, exec };
};

describe("the runner on a closed app", () => {
  it("opens it and runs the script once more", async () => {
    const app = fakeApp({ startsIn: 500 });
    const { runner, exec } = runnerFor(app);
    await expect(runner.run(SCRIPT)).resolves.toBe(7);
    expect(app.open).toHaveBeenCalledTimes(1);
    expect(exec).toHaveBeenCalledTimes(2);
  });

  it("holds a call that arrives while the app is starting until it is ready", async () => {
    const app = fakeApp({ startsIn: 1_000 });
    const states: AppState[] = [];
    let second: Promise<unknown> | undefined;
    const exec = vi.fn(async () => {
      states.push(app.state());
      return app.state() === "closed"
        ? JSON.stringify({ ok: false, error: { code: "APP_NOT_RUNNING", message: "x" } })
        : JSON.stringify({ ok: true, data: 7 });
    });
    const runner = createOsascriptRunner({
      osascriptPath: "/usr/bin/osascript",
      timeoutMs: 1_000,
      surface: SURFACE,
      exec,
      openApp: app.opener,
    });
    // Announced the moment it is seen starting: the window a second call falls in.
    app.warn.mockImplementation(() => {
      expect(app.state()).toBe("starting");
      second = runner.run(SCRIPT);
    });
    await expect(runner.run(SCRIPT)).resolves.toBe(7);
    await expect(second).resolves.toBe(7);
    expect(states).toEqual(["closed", "ready", "ready"]);
  });

  it("refuses, as before, when it does not open apps", async () => {
    const app = fakeApp();
    const { runner, exec } = runnerFor(app, false);
    await expect(runner.run(SCRIPT)).rejects.toBeInstanceOf(AppNotRunningError);
    expect(exec).toHaveBeenCalledTimes(1);
    await expect(runner.open?.()).resolves.toBe(false);
  });

  it("never runs a script again after osascript's own -600, which can come mid-write", async () => {
    const app = fakeApp();
    const exec = vi.fn(async () => {
      throw new AppNotRunningError(SURFACE);
    });
    const runner = createOsascriptRunner({
      osascriptPath: "/usr/bin/osascript",
      timeoutMs: 1_000,
      surface: SURFACE,
      exec,
      openApp: app.opener,
    });
    await expect(runner.run(SCRIPT)).rejects.toBeInstanceOf(AppNotRunningError);
    expect(exec).toHaveBeenCalledTimes(1);
    expect(app.open).not.toHaveBeenCalled();
  });

  it("opens nothing for a passive caller, across awaits, and does for one beside it", async () => {
    const app = fakeApp();
    const { runner } = runnerFor(app);
    await expect(
      passively(async () => {
        await Promise.resolve();
        expect(isPassive()).toBe(true);
        return runner.run(SCRIPT);
      }),
    ).rejects.toBeInstanceOf(AppNotRunningError);
    await expect(passively(() => runner.open!())).resolves.toBe(false);
    expect(app.open).not.toHaveBeenCalled();

    expect(isPassive()).toBe(false);
    await expect(runner.run(SCRIPT)).resolves.toBe(7);
  });
});
