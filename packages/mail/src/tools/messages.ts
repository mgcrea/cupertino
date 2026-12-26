import type { McpServer } from "@modelcontextprotocol/server";
import { z } from "zod";

import { truncateUtf8Body } from "../client/emlx.js";
import type { AppleMailClient } from "../client/mail.js";
import { messageRefArg, wrap } from "./util.js";

/**
 * Reading one message.
 *
 * `get_message` and `get_message_source` are deliberately separate tools. A
 * routine read should not drag two megabytes of base64 attachment and forty
 * Received: headers into the conversation; when you actually need those — chasing
 * a spoofed sender, say — you ask for them explicitly.
 */
export const registerMessageTools = (
  server: McpServer,
  client: AppleMailClient,
  allowWrites: boolean,
): void => {
  server.registerTool(
    "apple_mail_get_message",
    {
      description:
        "Read one message: decoded headers, the plain-text body, and a list of its attachments. " +
        "HTML-only mail is converted to text. Long bodies are truncated with an explicit marker " +
        "rather than silently cut. Reads the message file directly when Full Disk Access allows, " +
        "and otherwise asks Mail, which is slower but works — so this tool does not need the " +
        "search index.",
      inputSchema: z.object({
        ref: messageRefArg,
        maxBodyBytes: z
          .number()
          .int()
          .min(256)
          .max(2_000_000)
          .optional()
          .describe("Override the body truncation limit for this call."),
      }),
      annotations: { readOnlyHint: true },
    },
    async ({ ref, maxBodyBytes }) =>
      wrap(async () => {
        const { message, parsed, source, fallbackReason } = await client.getMessageBody(
          ref,
          maxBodyBytes ? { maxBodyBytes } : {},
        );

        if (!parsed) {
          // AppleScript fallback: Mail hands back display text, not MIME, so
          // there is no attachment manifest to report here. The body is held
          // to the same limit, and marked the same way, as the file lane's.
          const { body, truncated } = truncateUtf8Body(
            message.content ?? "",
            maxBodyBytes ?? client.config.bodyMaxBytes,
          );
          return {
            ref: message.ref,
            source,
            subject: message.subject,
            sender: message.sender,
            dateReceived: message.dateReceived,
            read: message.read,
            flagged: message.flagged,
            truncated,
            body,
            // The reason comes from an actual lookup rather than a fixed guess.
            // The old text always blamed Full Disk Access, which sent people to
            // a setting that was already correct whenever the real cause was a
            // mailbox path we failed to resolve.
            note:
              "Body came from Mail rather than the message file, so attachment details are not " +
              `available. ${fallbackReason ?? ""}`.trimEnd(),
          };
        }

        const missing = parsed.attachments
          .filter((a) => !a.retrievable && a.filename)
          .map((a) => a.filename);

        return {
          ref: message.ref,
          source,
          headers: parsed.headers,
          subject: message.subject ?? parsed.headers.subject,
          sender: message.sender ?? parsed.headers.from,
          dateReceived: message.dateReceived,
          read: message.read,
          flagged: message.flagged,
          bodyFrom: parsed.bodyFrom,
          truncated: parsed.truncated,
          body: parsed.body,
          attachments: parsed.attachments,
          // Derive the note from what was actually found, not from the file
          // layout. Keying it on `partial` alone produced a note saying sizes
          // read as 0 beside an attachment reporting 1 byte and inline: true.
          // Keying it on `inline` was the same mistake one level down: Mail
          // strips nearly every attachment to a sidecar that save_attachment
          // reads fine, so the note told agents to give up on files it could
          // fetch. Only an attachment whose sidecar is missing earns it, and
          // even that one save_attachment now has Mail download.
          ...(missing.length > 0
            ? {
                note:
                  `Not downloaded by Mail yet: ${missing.join(", ")}. Its bytes are not on ` +
                  "disk; apple_mail_save_attachment asks Mail to download it, which takes a " +
                  "few seconds per file and needs Mail online.",
              }
            : {}),
        };
      }),
  );

  server.registerTool(
    "apple_mail_list_open_drafts",
    {
      description:
        "Read the drafts the user has open in Mail right now — every compose window, with its " +
        "`composer` handle, subject, From, the recipients' names as shown, the text they wrote " +
        "separated from the quoted message below it, and the opening of that quote. Reach for " +
        "this when the user says 'review my draft', 'check this email before I send it' or " +
        "'what do you think of my reply' without naming a message: the draft in front of them " +
        "may never have been saved where a search finds it, and the window is the current text " +
        "either way. `main: true` marks the window in front. When Mail shows drafts as tabs " +
        "of one window, each tab is listed with its own handle, and one with " +
        '`tab: "background"` (a tab Mail is not showing) has its text, quote and recipients ' +
        "null: listing never switches tabs. `composer` is what " +
        "apple_mail_update_draft takes to edit that window directly; one listed with " +
        "`rebound: true` had its tab rebuilt by Mail since the handle was given and may be " +
        "another draft: it stays reference-only until its text is proved, so edit it by a " +
        "`savedDrafts` ref, then list again. Each draft carries " +
        "`savedDrafts`, the refs Mail autosaved under the same subject: read one with " +
        "apple_mail_get_message for recipient ADDRESSES, or pass it to apple_mail_update_draft " +
        "to rewrite or edit the body or add files in place. " +
        "`withheld` counts windows left out because of APPLE_MAIL_ACCOUNTS. " +
        "Read-only: nothing is focused, typed or brought to the front. `degraded: true` means " +
        "the windows could not be read, which is NOT the same as no draft being open.",
      inputSchema: z.object({
        quoteChars: z
          .number()
          .int()
          .min(0)
          .max(20_000)
          .optional()
          .describe(
            "How much of the quoted original to return per draft. Default 2000; 0 for none.",
          ),
      }),
      annotations: { readOnlyHint: true },
    },
    async ({ quoteChars }) => wrap(async () => client.listOpenDrafts({ quoteChars })),
  );

  server.registerTool(
    "apple_mail_get_message_source",
    {
      description:
        "Get the raw RFC 5322 source of a message — every header and the undecoded body. Use this " +
        "for header forensics (Received chains, SPF/DKIM/DMARC results, List-Unsubscribe), not for " +
        "reading mail: apple_mail_get_message gives you the readable version without the noise. " +
        "Capped and pageable in UTF-8 bytes: while truncated is true, pass the returned " +
        "nextOffset as offset for the next page. Pages never split a character.",
      inputSchema: z.object({
        ref: messageRefArg,
        offset: z
          .number()
          .int()
          .min(0)
          .optional()
          .describe("Byte offset to start from. Default 0."),
        maxBytes: z
          .number()
          .int()
          .min(256)
          .max(1_000_000)
          .optional()
          .describe("How many bytes to return. Default 32768."),
      }),
      annotations: { readOnlyHint: true },
    },
    async ({ ref, offset, maxBytes }) =>
      wrap(async () =>
        client.getMessageSource(ref, { offset: offset ?? 0, maxBytes: maxBytes ?? 32_768 }),
      ),
  );

  server.registerTool(
    "apple_mail_list_attachments",
    {
      description:
        "List a message's attachments: filename, MIME type, size and whether the bytes are present " +
        "locally. Metadata only — it never returns file contents. A size of 0 with a filename means " +
        "Mail stored the attachment outside the message file, which is normal.",
      inputSchema: z.object({ ref: messageRefArg }),
      annotations: { readOnlyHint: true },
    },
    async ({ ref }) =>
      wrap(async () => {
        const file = await client.readMessageFile(ref, { maxBodyBytes: 1024 });
        if (!file.parsed) {
          return {
            degraded: true,
            capability: "message-file",
            reason:
              "The message file was not read, and Mail's scripting interface does not expose a " +
              `MIME attachment manifest. ${file.fallbackReason}`.trimEnd(),
            hint: "See the `messageFile` section of apple_mail_diagnostics, which probes this lane.",
          };
        }
        const { parsed, source } = file;
        return { ref, source, count: parsed.attachments.length, attachments: parsed.attachments };
      }),
  );

  if (!allowWrites) return;

  server.registerTool(
    "apple_mail_save_attachment",
    {
      description:
        "Save one attachment to disk. It can only write into APPLE_MAIL_ATTACHMENT_DIR (default " +
        "~/Downloads) and will not overwrite an existing file unless you ask it to. An attachment " +
        "Mail has not downloaded (retrievable: false) is fetched by Mail from the server first, " +
        'which needs Mail online and can take a few seconds; `from` says "mail" ' +
        "then. Write-gated because it puts a file on the user's disk.",
      inputSchema: z.object({
        ref: messageRefArg,
        filename: z.string().min(1).describe("Exact filename from apple_mail_list_attachments."),
        overwrite: z.boolean().optional().describe("Replace an existing file. Default false."),
      }),
      annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: false },
    },
    async ({ ref, filename, overwrite }) =>
      wrap(async () => client.saveAttachment(ref, filename, overwrite ? { overwrite } : {})),
  );
};
