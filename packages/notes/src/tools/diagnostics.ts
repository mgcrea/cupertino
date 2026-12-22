import { buildBaseDiagnostics, passively } from "@mgcrea/mcp-apple-core";
import type { McpServer } from "@modelcontextprotocol/server";
import { z } from "zod";

import { BUILD_INFO } from "../build-info.js";
import type { AppleNotesClient } from "../client/notes.js";
import { ok, wrap } from "./util.js";

/**
 * Build the report.
 *
 * Split out of the tool registration so the `cupertino://notes/diagnostics`
 * resource can serve the same bytes. Two renderings of one probe: duplicated,
 * the resource and the tool would drift, and the disagreement would surface as
 * "the diagnostics lied" — the one thing this file must never do.
 */
export const buildDiagnostics = async (
  client: AppleNotesClient,
  ctx: { allowWrites: boolean },
): Promise<Record<string, unknown>> => {
  // A report on what is running must not be what starts it.
  const lanes = await passively(() => client.lanes());
  const located = client.locate();
  const accounts = lanes.applescript === "live" ? await passively(() => client.accounts()) : [];

  const fullDiskAccess = located.readable
    ? "granted"
    : located.exists
      ? "denied"
      : "unknown (no store found)";

  const base = buildBaseDiagnostics({
    build: BUILD_INFO,
    config: client.config,
    allowWrites: ctx.allowWrites,
  });

  return {
    ...base,
    // Out of `server` and into its own key. It lived under `server` on this
    // surface and two others, which is why they could not report their own
    // version: the one field that block is for had been given away.
    lanes,
    permissions: {
      automation: lanes.applescript === "live" ? "granted" : "denied-or-notes-not-running",
      fullDiskAccess,
      ...(located.readable
        ? {}
        : {
            howToGrant: [
              "System Settings > Privacy & Security > Full Disk Access",
              "Add the app that launches this server (Terminal, iTerm, VS Code, Claude...), then restart it.",
              "Granting it to Notes.app does nothing — the reader needs the permission, not Notes.",
            ],
          }),
    },
    store: {
      path: located.storePath,
      exists: located.exists,
      readable: located.readable,
      sizeBytes: located.size,
      walPresent: located.walPresent,
      walSizeBytes: located.walSizeBytes,
      fingerprint: lanes.storeFingerprint,
      reason: located.reason,
    },
    accounts,
    settings: {
      ...base.settings,
      accountAllowlist: client.config.accounts,
      indexMode: client.config.indexMode,
      maxResults: client.config.maxResults,
      // The Apple Events listing cap. Reported because list_notes now names it
      // when it is what ended a list, and a number in an error is only useful
      // if there is somewhere to go and see what it is.
      degradedMaxNotes: client.config.degradedMaxNotes,
      searchCacheTtlMs: client.config.searchCacheTtlMs,
      attachmentDir: client.config.attachmentDir,
    },
    caveats: [
      "Without Full Disk Access the index lane is unavailable: search falls back to an " +
        "Apple Events bulk scan, which is fine on a small library and degrades linearly.",
      `Listings over Apple Events stop at ${client.config.degradedMaxNotes} notes whatever ` +
        "`limit` says. When that is what ended a list, list_notes says so in a `note` field " +
        "rather than returning a short list silently.",
      "Password-protected notes are encrypted at rest; no permission makes them readable.",
      "Attachment bytes need Full Disk Access — the scripting dictionary carries no file path.",
    ],
  };
};

/**
 * One tool that answers "why is this not working".
 *
 * Lanes are probed before anything else is read, because the first Apple Event
 * is what triggers the Automation prompt: reading accounts first and probing
 * afterwards makes the two disagree whenever that first event loses the race.
 */
export const registerDiagnosticsTools = (
  server: McpServer,
  client: AppleNotesClient,
  ctx: { allowWrites: boolean },
): void => {
  server.registerTool(
    "apple_notes_diagnostics",
    {
      description:
        "Report which lanes are live, which macOS permissions are granted, and what each " +
        "missing one is blocking. Start here when a tool fails, or answers from the Apple " +
        "Events lane when you expected the index — it names the exact System Settings pane to " +
        "open.",
      inputSchema: z.object({}),
      annotations: { readOnlyHint: true },
    },
    async () => wrap(() => buildDiagnostics(client, ctx)).then((r) => r ?? ok({})),
  );
};
