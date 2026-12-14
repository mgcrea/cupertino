import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";

import { afterAll, beforeAll, describe, expect, it } from "vitest";

import { scanBodies } from "../src/client/body-scan.js";
import { createEmlxLookupCache, lookupEmlx, shardPath } from "../src/client/emlx.js";

/**
 * The scan keeps the server answering while it reads, stops when asked, and
 * does its directory work once per mailbox rather than once per message.
 * Synthetic `.emlx` files in a temp tree; no Mail, no index, no grant.
 */

let root: string;
let account: string;

const emlx = (body: string): string => {
  const mime = ["From: sam@example.com", "Subject: S", "Content-Type: text/plain", "", body].join(
    "\n",
  );
  return `${Buffer.byteLength(mime, "utf8")}\n${mime}<?xml version="1.0"?><plist></plist>`;
};

/** Writes `<account>/<mailbox path>/<uuid>/Data/<shard>/Messages/<rowid>.emlx`. */
const write = (mboxPath: string[], rowid: number, body: string, shard = shardPath(rowid)) => {
  const path = join(account, ...mboxPath, "uuid-1", "Data", shard, "Messages", `${rowid}.emlx`);
  mkdirSync(dirname(path), { recursive: true });
  writeFileSync(path, emlx(body));
  return path;
};

const paths = new Map<number, string>();
const ROWIDS = Array.from({ length: 40 }, (_, i) => 1000 + i);

beforeAll(() => {
  root = mkdtempSync(join(tmpdir(), "mcp-apple-mail-scan-nb-"));
  account = join(root, "account");
  for (const rowid of ROWIDS) {
    paths.set(rowid, write(["INBOX.mbox"], rowid, rowid % 7 === 0 ? "the needle" : "hay"));
  }
});

afterAll(() => rmSync(root, { recursive: true, force: true }));

const busyWait = (ms: number) => {
  const until = performance.now() + ms;
  while (performance.now() < until) {
    // Stands in for a slow synchronous read.
  }
};

describe("scanBodies yields to the event loop", () => {
  it("lets queued callbacks run mid-scan", async () => {
    let located = 0;
    let seenAt: number | null = null;
    setImmediate(() => {
      seenAt = located;
    });
    const out = await scanBodies({
      candidates: ROWIDS,
      term: "needle",
      bound: 100,
      maxBytes: 65_536,
      sliceMs: 0,
      locate: (rowid) => {
        located += 1;
        return paths.get(rowid) ?? null;
      },
    });
    expect(out.status).toBe("ok");
    expect(seenAt).not.toBeNull();
    expect(seenAt!).toBeLessThan(ROWIDS.length);
  });

  it("yields within the default slice when reads are slow", async () => {
    let located = 0;
    let seenAt: number | null = null;
    setImmediate(() => {
      seenAt = located;
    });
    await scanBodies({
      candidates: ROWIDS.slice(0, 20),
      term: "needle",
      bound: 100,
      maxBytes: 65_536,
      locate: (rowid) => {
        located += 1;
        busyWait(3);
        return paths.get(rowid) ?? null;
      },
    });
    // 20 × 3 ms is well past one 10 ms slice: the callback ran before the end.
    expect(seenAt).not.toBeNull();
    expect(seenAt!).toBeLessThan(20);
  });

  it("returns the same answer as an unsliced scan", async () => {
    const run = (sliceMs: number) =>
      scanBodies({
        candidates: ROWIDS,
        term: "NEEDLE",
        bound: 100,
        maxBytes: 65_536,
        sliceMs,
        locate: (rowid) => paths.get(rowid) ?? null,
      });
    const sliced = await run(0);
    const whole = await run(60_000);
    expect(sliced.status === "ok" && sliced.matched).toEqual(ROWIDS.filter((r) => r % 7 === 0));
    if (sliced.status !== "ok" || whole.status !== "ok") throw new Error("not ok");
    expect(sliced.matched).toEqual(whole.matched);
    expect(sliced.scanned).toBe(ROWIDS.length);
  });
});

describe("scanBodies cancellation", () => {
  it("rejects without reading anything when already aborted", async () => {
    const controller = new AbortController();
    controller.abort(new Error("gone"));
    let located = 0;
    await expect(
      scanBodies({
        candidates: ROWIDS,
        term: "needle",
        bound: 100,
        maxBytes: 65_536,
        signal: controller.signal,
        locate: () => {
          located += 1;
          return null;
        },
      }),
    ).rejects.toThrow("gone");
    expect(located).toBe(0);
  });

  it("stops at the next message once aborted, and returns no partial answer", async () => {
    const controller = new AbortController();
    let located = 0;
    const scan = scanBodies({
      candidates: ROWIDS,
      term: "needle",
      bound: 100,
      maxBytes: 65_536,
      signal: controller.signal,
      locate: (rowid) => {
        located += 1;
        if (located === 3) controller.abort();
        return paths.get(rowid) ?? null;
      },
    });
    await expect(scan).rejects.toMatchObject({ name: "AbortError" });
    expect(located).toBe(3);
  });

  it("hears an abort raised from the event loop while it scans", async () => {
    // The realistic path: `notifications/cancelled` arrives as I/O, which can
    // only be read because the scan yields.
    const controller = new AbortController();
    setImmediate(() => controller.abort(new Error("cancelled by client")));
    let located = 0;
    await expect(
      scanBodies({
        candidates: ROWIDS,
        term: "needle",
        bound: 100,
        maxBytes: 65_536,
        sliceMs: 0,
        signal: controller.signal,
        locate: (rowid) => {
          located += 1;
          return paths.get(rowid) ?? null;
        },
      }),
    ).rejects.toThrow("cancelled by client");
    expect(located).toBeLessThan(ROWIDS.length);
  });

  it("still refuses over the bound before anything else", async () => {
    const out = await scanBodies({
      candidates: ROWIDS,
      term: "needle",
      bound: 10,
      maxBytes: 65_536,
      signal: new AbortController().signal,
      locate: () => {
        throw new Error("must not locate");
      },
    });
    expect(out).toEqual({ status: "over-bound", candidates: ROWIDS.length, bound: 10 });
  });
});

describe("lookupEmlx with a request-local cache", () => {
  it("finds the same files as an uncached lookup, listing the mailbox once", () => {
    const cache = createEmlxLookupCache();
    for (const rowid of ROWIDS.slice(0, 10)) {
      const cached = lookupEmlx({ accountDirectory: account, mailbox: "INBOX", rowid, cache });
      const plain = lookupEmlx({ accountDirectory: account, mailbox: "INBOX", rowid });
      expect(cached).toEqual(plain);
      expect(cached.found && cached.path).toBe(paths.get(rowid));
    }
    expect([...cache.keys()]).toEqual([`ls\0${join(account, "INBOX.mbox")}`]);
  });

  it("resolves a nested mailbox once and reuses it", () => {
    const nested = write(["[Gmail].mbox", "All Mail.mbox"], 5001, "nested");
    const nested2 = write(["[Gmail].mbox", "All Mail.mbox"], 5002, "nested");
    const cache = createEmlxLookupCache();
    const a = lookupEmlx({ accountDirectory: account, mailbox: "All Mail", rowid: 5001, cache });
    const b = lookupEmlx({ accountDirectory: account, mailbox: "All Mail", rowid: 5002, cache });
    expect(a.found && a.path).toBe(nested);
    expect(b.found && b.path).toBe(nested2);
    const mboxKeys = [...cache.keys()].filter((k) => k.startsWith("mbox\0"));
    expect(mboxKeys).toEqual([`mbox\0${account}\0All Mail`]);
  });

  it("keeps the slow path: a file off the derived shard is still found, walk cached", () => {
    const odd = write(["Archive.mbox"], 7001, "odd", "elsewhere");
    const cache = createEmlxLookupCache();
    const found = lookupEmlx({ accountDirectory: account, mailbox: "Archive", rowid: 7001, cache });
    expect(found.found && found.path).toBe(odd);
    const missing = lookupEmlx({
      accountDirectory: account,
      mailbox: "Archive",
      rowid: 7002,
      cache,
    });
    expect(missing.found).toBe(false);
    expect([...cache.keys()].filter((k) => k.startsWith("data\0"))).toEqual([
      `data\0${join(account, "Archive.mbox", "uuid-1", "Data")}`,
    ]);
  });
});
