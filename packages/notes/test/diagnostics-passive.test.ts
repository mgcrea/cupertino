import { isPassive, type OsascriptRunner } from "@mgcrea/mcp-apple-core";
import { expect, it, vi } from "vitest";

import { AppleNotesClient } from "../src/client/notes.js";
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
  const config = loadConfig({ APPLE_NOTES_STORE: "/nonexistent/store" });
  await buildDiagnostics(new AppleNotesClient({ config, osascript }), { allowWrites: false }).catch(
    () => undefined,
  );
  expect(passive.length).toBeGreaterThan(0);
  expect(passive).not.toContain(false);
});
