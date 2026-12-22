import { isPassive, type OsascriptRunner } from "@mgcrea/mcp-apple-core";
import { expect, it, vi } from "vitest";

import { AppleRemindersClient } from "../src/client/reminders.js";
import { loadConfig } from "../src/config.js";
import { buildDiagnostics } from "../src/tools/diagnostics.js";

it("diagnostics never opens the app it reports on", async () => {
  const passive: boolean[] = [];
  const osascript: OsascriptRunner = {
    run: vi.fn(async () => {
      passive.push(isPassive());
      return [];
    }) as OsascriptRunner["run"],
  };
  const config = loadConfig({ APPLE_REMINDERS_STORE: "/nonexistent/store" });
  await buildDiagnostics(new AppleRemindersClient({ config, osascript }), {
    allowWrites: false,
  }).catch(() => undefined);
  expect(passive.length).toBeGreaterThan(0);
  expect(passive).not.toContain(false);
});
