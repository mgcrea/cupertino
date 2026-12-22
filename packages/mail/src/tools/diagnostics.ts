import { buildBaseDiagnostics, passively } from "@mgcrea/mcp-apple-core";
import type { McpServer } from "@modelcontextprotocol/server";
import { z } from "zod";

import { BUILD_INFO } from "../build-info.js";
import type { AppleMailClient } from "../client/mail.js";
import type { ToolContext } from "./index.js";
import { wrap } from "./util.js";

/**
 * Build the report.
 *
 * Split out of the tool registration so the `cupertino://mail/diagnostics`
 * resource can serve the same bytes. Two renderings of one probe: duplicated,
 * the resource and the tool would drift, and the disagreement would surface as
 * "the diagnostics lied" — the one thing this file must never do.
 */
export const buildDiagnostics = (
  client: AppleMailClient,
  ctx: ToolContext,
  // A report on what is running must not be what starts it.
): Promise<Record<string, unknown>> => passively(() => report(client, ctx));

const report = async (
  client: AppleMailClient,
  ctx: ToolContext,
): Promise<Record<string, unknown>> => {
  // Probe the lanes FIRST. lanes() is the call that retries past the
  // cold-start Automation prompt, and a successful probe caches the
  // accounts — so the account list below is read from the same evidence
  // the lane status is derived from. Doing it the other way round makes
  // the two disagree whenever the first Apple Event loses the race.
  const lanes = await client.lanes();
  const located = await client.locate();
  // End-to-end probe of the message-file lane: resolve a real message to
  // a path and read a byte of it. Without this the report can say Full
  // Disk Access is granted while every file read on an account fails.
  const messageFile = await client.probeMessageFile();
  // Cheap, and the two permissions nothing else in this report would reveal.
  const composer = await client.composerAccess();
  const axReach = await client.composerAxReach();

  let accounts: unknown[] = [];
  let accountsError: string | null = null;
  try {
    accounts = (await client.accounts()).map((a) => ({
      id: a.id,
      name: a.name,
      enabled: a.enabled,
      type: a.accountType,
      emailAddresses: a.emailAddresses,
      mailboxCount: a.mailboxes.length,
      // Headers-only caching means .emlx bodies are not on disk and the
      // body lane has to fall back to a per-message Apple Event.
      messageCaching: a.messageCaching,
    }));
  } catch (err) {
    accountsError = err instanceof Error ? err.message : String(err);
  }

  const indexAgeSeconds = located.mtime
    ? Math.max(0, Math.round((Date.now() - Date.parse(located.mtime)) / 1000))
    : null;

  const base = buildBaseDiagnostics({
    build: BUILD_INFO,
    config: client.config,
    allowWrites: ctx.allowWrites,
  });

  return {
    ...base,
    lanes,
    messageFile,
    /*
     * Body search is its own lane and reports as one, because "it found
     * nothing" and "it could not look" are the two answers a caller must
     * never confuse. It rides on the message-file lane — no file, no body
     * — so its readiness is that lane's readiness plus a declared bound.
     */
    bodySearch: {
      available: messageFile.some((p) => p.status === "ok"),
      via: "index narrows, message files are scanned",
      reason: messageFile.some((p) => p.status === "ok")
        ? null
        : "Body search reads .emlx files, and no account produced one. An account cached " +
          "headers-only has no bodies on disk at all; otherwise this is the message-file " +
          "lane failing, which the messageFile block above explains per account.",
      scanBound: client.config.bodyScanMax,
      readBytesPerMessage: client.config.bodyScanBytes,
      note:
        "There is no body index on macOS to use: the Envelope Index has no FTS table, and " +
        "the Spotlight volume index excludes ~/Library entirely. Cost is linear in the " +
        "messages left by the other filters, so a body search wants a narrowing filter.",
    },
    permissions: {
      automation: lanes.applescript === "live" ? "granted" : "denied-or-mail-not-running",
      // Only the composer needs this, so it is granted independently of the
      // other two and denied without affecting anything else in this report.
      // Both only matter to the composer, so they are granted independently of
      // the other two and denied without affecting anything else in this report.
      accessibility: composer.accessibility,
      automationSystemEvents: composer.systemEvents,
      // The one line here that is a measurement rather than a claim: whether
      // Mail's windows could actually be named. `accessibility` above answers
      // for an identity, and the two have been seen to disagree — the app's own
      // process reporting trusted while the server it spawned reports the
      // opposite — so when they conflict, this is the one to believe.
      composerUiRead: composer.uiRead,
      ...(composer.windows ? { composerWindowsSeen: composer.windows } : {}),
      // WHICH lane fills a composer, which decides whether the two grants above
      // are both needed. `accessibility` reaches Mail's composer through
      // Cupertino's own native driver and needs Accessibility alone;
      // `system-events` is the fallback for a server nobody is hosting — a
      // package installed from npm and run by hand — and needs both.
      composerLane: client.composerLane,
      // The functional read on the native lane, and the same rule as
      // `composerUiRead`: `composerLane` says which lane is configured, which is
      // a claim about the environment. This is whether it can actually see
      // Mail's windows.
      ...(axReach
        ? {
            // "refused" is the app declining to lend, not a grant: see `MailAxLane.reach`.
            composerAxRead: axReach.ok
              ? "granted"
              : axReach.refusal === null
                ? "denied"
                : "refused",
            ...(axReach.refusal === null ? {} : { composerAxRefusal: axReach.refusal }),
            ...(axReach.windows ? { composerAxWindowsSeen: axReach.windows } : {}),
          }
        : {}),
      ...(client.composerLane === "accessibility"
        ? {
            composerLaneNote:
              "This server is hosted by Cupertino, so a composer is driven through the app's " +
              "own Accessibility driver, for a new message as for a reply or forward: the body " +
              "is pasted, never assigned. Automation to System Events is NOT required for it, " +
              "and `automationSystemEvents` above can be denied. The one exception is a new " +
              "message with no subject that is sent at once, or saved with no body or files: " +
              "it still has its body assigned and then needs System Events to take off the " +
              "quotation Mail wraps an assigned body in; without it, the result says " +
              "`quoted: true` and the message is not sent.",
          }
        : {}),
      ...((composer.uiRead === "granted" && composer.systemEvents === "granted") ||
      client.composerLane === "accessibility"
        ? {}
        : {
            composerNote:
              "Filling a Mail composer goes through System Events, which needs BOTH of the " +
              "above: Automation to System Events (a different grant from Automation to Mail) " +
              "and Accessibility. Until both are granted, apple_mail_reply_to_message and " +
              "apple_mail_forward_message fail with COMPOSER_NOT_FOUND while every other tool " +
              "works, and apple_mail_send_message leaves its body wrapped as a QUOTATION that " +
              "recipients see — reported as `quoted: true`, and never sent that way. Grant them to the Cupertino bundle that is RUNNING — not to your terminal " +
              "and not to node: the app is the process macOS holds responsible, and the servers " +
              "do inherit its identity. If Cupertino's own Settings shows a GREEN Accessibility " +
              "row while `composerUiRead` above says denied, believe this line and not the row: " +
              "one bundle identifier can hold several Accessibility entries at once, one per " +
              "path and signature it has been granted at (an installed copy, a development " +
              "build, each earlier reinstall), and the two checks can match different ones. The " +
              "cure is to clear them all and grant once, from the bundle that is running: " +
              "`tccutil reset Accessibility io.mgcrea.cupertino`, then Ask… in Cupertino's " +
              "Settings — it reported resetting FOUR entries the first time this was hit. " +
              "Accessibility is in System Settings > " +
              "Privacy & Security > Accessibility; Automation is under Automation. If the app " +
              "is already listed, toggle it off and on — the grant goes stale when the bundle " +
              "is reinstalled. Then quit Cupertino and open it again: the servers are children " +
              "of the running app, and a child started before the grant does not see it — which " +
              "is what `accessibility: denied` beside a green Accessibility row in Cupertino's " +
              "own Settings means.",
          }),
      fullDiskAccess: located.readable
        ? "granted"
        : located.exists
          ? "denied"
          : "unknown (no index file found)",
      ...(located.readable
        ? {}
        : {
            howToGrant: [
              "System Settings > Privacy & Security > Full Disk Access",
              "Add the app that launches this server (Terminal, iTerm, VS Code, Claude...), then restart it.",
              "Granting it to Mail.app does nothing — the reader needs the permission, not Mail.",
            ],
          }),
    },
    mailData: {
      root: located.mailRoot,
      dataVersion: located.dataVersion,
      envelopeIndex: located.envelopeIndexPath,
      foundVia: located.strategy,
      exists: located.exists,
      readable: located.readable,
      sizeBytes: located.sizeBytes,
      indexAgeSeconds,
      // A -wal means some mail may live outside the main file. Whether a
      // given read would miss it depends on checkpoint timing, which is
      // exactly why the server opens with mode=ro and does not gamble.
      walPresent: located.walPresent,
      walSizeBytes: located.walSizeBytes,
      reason: located.reason,
    },
    settings: {
      ...base.settings,
      accountAllowlist: client.config.accounts.length ? client.config.accounts : "(all accounts)",
      indexMode: client.config.indexMode,
      degradedMaxMessages: client.config.degradedMaxMessages,
      bodyScanMax: client.config.bodyScanMax,
      maxResults: client.config.maxResults,
      attachmentDir: client.config.attachmentDir,
    },
    accounts,
    ...(accountsError ? { accountsError } : {}),
    caveats: [
      "`messageFile` is per account on purpose: mailbox layout differs by provider, so one " +
        "account's lane can be dead while another's works. `unreachable` with " +
        "`fullDiskAccess: granted` means the path was wrong, not the permission.",
      "Mailbox `unread` from the AppleScript lane is Mail's cached badge value and can " +
        "disagree with the real count (observed: 0 reported for a mailbox with 1618 unread " +
        "messages). Counts are labelled with their source; prefer the index when it is live.",
    ],
  };
};

/**
 * The first tool anyone should call when something looks wrong. Every
 * permission this server depends on is invisible until you ask for it, and the
 * failure modes (a TCC denial, a stale index, a mailbox that reports zero
 * unread) all look like "the tool is broken" from the outside.
 */
export const registerDiagnosticsTools = (
  server: McpServer,
  client: AppleMailClient,
  ctx: ToolContext,
): void => {
  server.registerTool(
    "apple_mail_diagnostics",
    {
      description:
        "Report what this server can currently do and why. Shows whether Mail is running, whether " +
        "Automation and Full Disk Access are granted, where Mail's data lives, whether the search " +
        "index is readable and how stale it is, whether the message file lane actually resolves " +
        "and reads a real message per account, per-account message caching, and the active " +
        "write/allowlist settings. Call this first whenever a tool returns `degraded: true` or a " +
        "permission error — it names the exact System Settings pane to open.",
      inputSchema: z.object({}),
      annotations: { readOnlyHint: true },
    },
    async () => wrap(() => buildDiagnostics(client, ctx)),
  );
};
