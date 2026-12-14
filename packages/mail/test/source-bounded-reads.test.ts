import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { Client, InMemoryTransport } from "@modelcontextprotocol/client";
import { McpServer } from "@modelcontextprotocol/server";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

import { pageUtf8, readEmlxSource, splitEmlx, truncateUtf8Body } from "../src/client/emlx.js";
import type { AppleMailClient } from "../src/client/mail.js";
import { registerMessageTools } from "../src/tools/messages.js";

/*
 * Counts what the file lane reads. node:fs is passed through untouched; the
 * spies only record, so the files below are real files on a real disk.
 */
const io = vi.hoisted(() => ({ readSyncBytes: 0, readFileSyncCalls: [] as string[] }));
vi.mock("node:fs", async (importOriginal) => {
  const fs = await importOriginal<typeof import("node:fs")>();
  const countedReadSync = ((fd: number, buf: Buffer, off: number, len: number, pos: number) => {
    io.readSyncBytes += len;
    return fs.readSync(fd, buf, off, len, pos);
  }) as typeof fs.readSync;
  const countedReadFileSync = ((path: unknown, ...rest: unknown[]) => {
    io.readFileSyncCalls.push(String(path));
    return (fs.readFileSync as (...a: unknown[]) => unknown)(path, ...rest);
  }) as typeof fs.readFileSync;
  const spied = { readSync: countedReadSync, readFileSync: countedReadFileSync };
  return { ...fs, ...spied, default: { ...fs, ...spied } };
});

const PLIST =
  '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>flags</key><integer>1</integer></dict></plist>';

const emlx = (mime: string): Buffer => {
  const body = Buffer.from(mime, "utf8");
  return Buffer.concat([Buffer.from(`${body.length}\n`, "ascii"), body, Buffer.from(PLIST)]);
};

let dir: string;
beforeAll(() => {
  dir = mkdtempSync(join(tmpdir(), "mail-source-"));
});
afterAll(() => rmSync(dir, { recursive: true, force: true }));
beforeEach(() => {
  io.readSyncBytes = 0;
  io.readFileSyncCalls = [];
});

const write = (name: string, bytes: Buffer): string => {
  const path = join(dir, name);
  writeFileSync(path, bytes);
  return path;
};

/** What readEmlxSource returned before it stopped loading the whole file. */
const wholeFilePage = (path: string, offset: number, maxBytes: number) =>
  pageUtf8(splitEmlx(readFileSync(path)), offset, maxBytes);

describe("readEmlxSource with bounded reads", () => {
  const MIME =
    "From: Zoë <z@exemple.fr>\r\nSubject: Réunion été \u{1F600} 日本語\r\n\r\nCafé crème \u{1F600}\r\n";

  it("matches the whole-file page at every offset and page size", () => {
    const path = write("every.emlx", emlx(MIME));
    const total = Buffer.byteLength(MIME);
    for (const maxBytes of [1, 2, 3, 4, 5, 7, 11, 64, total, total + 10]) {
      for (let offset = 0; offset <= total + 5; offset++) {
        expect(readEmlxSource(path, { offset, maxBytes }), `${offset}/${maxBytes}`).toEqual(
          wholeFilePage(path, offset, maxBytes),
        );
      }
    }
  });

  it("pages back into the exact message, without the plist trailer", () => {
    const path = write("join.emlx", emlx(MIME));
    const pages: string[] = [];
    let offset = 0;
    for (;;) {
      const page = readEmlxSource(path, { offset, maxBytes: 9 });
      pages.push(page.source);
      if (!page.truncated) break;
      expect(page.nextOffset).toBeGreaterThan(offset);
      offset = page.nextOffset;
    }
    expect(pages.join("")).toBe(MIME);
    expect(pages.join("")).not.toContain("�");
  });

  /* The same container rules splitEmlx applies, edge cases included. */
  it.each([
    ["no newline at all", Buffer.from("Subject: été sans préfixe", "utf8")],
    ["a prefix that is not a number", Buffer.from("garbage\nSubject: été\r\n\r\nx", "utf8")],
    ["a zero prefix", Buffer.from("0\nSubject: été\r\n\r\nx", "utf8")],
    ["a prefix longer than the file", Buffer.from("9999\nSubject: été\r\n\r\nx", "utf8")],
    ["a padded prefix", Buffer.from("  12 \nSubject: été trailer", "utf8")],
    ["an empty file", Buffer.alloc(0)],
    ["a newline past the first read chunk", Buffer.from(`${"é".repeat(5000)}\nrest`, "utf8")],
  ])("splits %s as splitEmlx does", (_name, bytes) => {
    const path = write("edge.emlx", bytes);
    for (const [offset, maxBytes] of [
      [0, 5],
      [0, 100_000],
      [3, 4],
      [7, 9],
      [50_000, 10],
    ] as const) {
      expect(readEmlxSource(path, { offset, maxBytes })).toEqual(
        wholeFilePage(path, offset, maxBytes),
      );
    }
  });

  it("reads one page of a large message, not the file", () => {
    // ~6 MB of multibyte body behind a short header.
    const mime = `Subject: gros\r\n\r\n${"é€\u{1F600}".repeat(700_000)}`;
    const path = write("large.emlx", emlx(mime));
    io.readSyncBytes = 0;
    io.readFileSyncCalls = [];

    const page = readEmlxSource(path, { offset: 3_000_001, maxBytes: 32_768 });

    expect(io.readFileSyncCalls).toEqual([]);
    // The prefix chunk, the page, and the few bytes either side of it.
    expect(io.readSyncBytes).toBeLessThan(32_768 + 4096 + 8);
    expect(page.totalBytes).toBe(Buffer.byteLength(mime));
    expect(page.truncated).toBe(true);
    expect(page.source).not.toContain("�");
    expect(page).toEqual(wholeFilePage(path, 3_000_001, 32_768));
  });
});

describe("truncateUtf8Body", () => {
  it("leaves a body within the limit alone", () => {
    expect(truncateUtf8Body("Café", 5)).toEqual({ body: "Café", truncated: false });
  });

  it("cuts on a character boundary and marks the cut", () => {
    // "Caf" is 3 bytes; a 4-byte cap lands inside the é.
    const { body, truncated } = truncateUtf8Body("Café crème", 4);
    expect(truncated).toBe(true);
    expect(body).toBe("Caf\n\n[truncated: 12 bytes total]");
  });
});

/** A server whose client always takes the AppleScript lane, answering `content`. */
const connectFallback = async (content: string, bodyMaxBytes = 262_144) => {
  const getMessageBody = vi.fn(async () => ({
    message: {
      ref: "ref-1",
      subject: "Long",
      sender: "a@b.c",
      dateReceived: "2026-12-01T00:00:00Z",
      read: true,
      flagged: false,
      content,
    },
    parsed: null,
    source: "applescript" as const,
    fallbackReason: "No message file.",
  }));
  const fake = { getMessageBody, config: { bodyMaxBytes } } as unknown as AppleMailClient;
  const server = new McpServer({ name: "test", version: "0.0.0" });
  registerMessageTools(server, fake, false);
  const [a, b] = InMemoryTransport.createLinkedPair();
  const client = new Client({ name: "test", version: "0.0.0" });
  await Promise.all([server.connect(b), client.connect(a)]);
  const call = async (args: Record<string, unknown> = {}) => {
    const result = await client.callTool({
      name: "apple_mail_get_message",
      arguments: { ref: "ref-1", ...args },
    });
    return JSON.parse((result.content as { text: string }[])[0]!.text) as {
      body: string;
      truncated: boolean;
      source: string;
    };
  };
  return { call };
};

describe("apple_mail_get_message on the AppleScript fallback", () => {
  it("caps Mail's content at maxBodyBytes and says so", async () => {
    const content = "é".repeat(400); // 800 bytes
    const { call } = await connectFallback(content);
    const out = await call({ maxBodyBytes: 301 });
    expect(out.source).toBe("applescript");
    expect(out.truncated).toBe(true);
    // 301 bytes lands inside an é: the cut backs off to 300 bytes, 150 characters.
    expect(out.body).toBe(`${"é".repeat(150)}\n\n[truncated: 800 bytes total]`);
    expect(out.body).not.toContain("�");
  });

  it("falls back to the configured limit when the call names none", async () => {
    const { call } = await connectFallback("x".repeat(2_000), 1_024);
    const out = await call();
    expect(out.truncated).toBe(true);
    expect(out.body.startsWith("x".repeat(1_024) + "\n\n[truncated: 2000 bytes total]")).toBe(true);
  });

  it("returns a short body whole with truncated false", async () => {
    const { call } = await connectFallback("Bonjour, à demain.");
    const out = await call({ maxBodyBytes: 256 });
    expect(out).toMatchObject({ body: "Bonjour, à demain.", truncated: false });
  });
});
