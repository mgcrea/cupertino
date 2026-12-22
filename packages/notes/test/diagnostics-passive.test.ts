import { AppNotRunningError, isPassive, type OsascriptRunner } from "@mgcrea/mcp-apple-core";
import { expect, it } from "vitest";

import { AppleNotesClient } from "../src/client/notes.js";
import { loadConfig } from "../src/config.js";
import { buildDiagnostics } from "../src/tools/diagnostics.js";

/** `isPassive` is what the runner asks before it opens an app. */
it.each([true, false])(
  "diagnostics never opens the app it reports on (running: %s)",
  async (up) => {
    const passive: boolean[] = [];
    const osascript: OsascriptRunner = {
      run: (async () => {
        passive.push(isPassive());
        if (!up) throw new AppNotRunningError({ appName: "Test", envPrefix: "TEST" });
        return [];
      }) as OsascriptRunner["run"],
    };
    const config = loadConfig({ APPLE_NOTES_STORE: "/nonexistent/store" });
    await buildDiagnostics(new AppleNotesClient({ config, osascript }), { allowWrites: false });
    // Closed, the probe is sent twice, the second from behind a timer.
    expect(passive.length).toBeGreaterThan(up ? 0 : 1);
    expect(passive).not.toContain(false);
  },
);
