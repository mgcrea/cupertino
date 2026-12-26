import {
  closeSync,
  existsSync,
  fstatSync,
  openSync,
  readdirSync,
  readFileSync,
  readSync,
  statSync,
} from "node:fs";
import { basename, dirname, join, relative, sep } from "node:path";

import { AttachmentNotStoredError, PreconditionError } from "./errors.js";
import {
  attachmentParts,
  bestBody,
  hasContent,
  listAttachments,
  parsePart,
  partBytes,
  partNumbers,
  sameAttachmentName,
  summaryHeaders,
  type Attachment,
  type MimePart,
} from "./mime.js";

/**
 * Reading Apple's `.emlx` message files.
 *
 * The container is simple:
 *
 *     1255\n                       <- byte length of the MIME payload
 *     From: ...                    <- exactly that many bytes of RFC 5322
 *     <?xml ...><plist>...</plist> <- Apple's own metadata trailer
 *
 * `.partial.emlx` is the same container with attachment bodies stripped out
 * into a sibling `Attachments/` tree, which is why an attachment can be listed
 * with a name and type but no bytes.
 *
 * The hard part is not the format, it is finding the file. The directory layout
 * is undocumented, so we derive the path, verify it, and fall back to scanning
 * — the derivation is a fast path, not a promise.
 */

export type ParsedMessage = {
  headers: Record<string, string | null>;
  body: string;
  bodyFrom: "text/plain" | "text/html" | "none";
  /**
   * `retrievable` says whether the bytes are on disk. When they are not,
   * save_attachment has Mail download them, which needs Mail running and online.
   */
  attachments: (Attachment & { retrievable: boolean })[];
  truncated: boolean;
  sizeBytes: number;
  path: string;
  partial: boolean;
};

/** Hard ceiling, independent of the body budget: some mail is enormous. */
const MAX_FILE_BYTES = 25 * 1024 * 1024;

/**
 * The undocumented shard rule: take floor(id / 1000), then use its decimal
 * digits in REVERSE order as nested directory names. Message 198577 lands in
 * `Data/8/9/1/Messages/198577.emlx`. Confirmed 5/5 against a live mail store.
 */
export const shardPath = (rowid: number): string =>
  String(Math.floor(rowid / 1000))
    .split("")
    .toReversed()
    .join("/");

export type LocateMessageOptions = {
  accountDirectory: string;
  /** Mailbox name as Mail spells it, e.g. "INBOX" or "All Mail". */
  mailbox: string;
  rowid: number;
  /**
   * Shares directory work across a batch of lookups (a body scan). Without it
   * each lookup lists the mailbox directory again and each miss repeats both
   * walks. Request-local: build one per batch, never keep it, since a cached
   * listing does not see a mailbox Mail creates meanwhile.
   */
  cache?: EmlxLookupCache | undefined;
};

/** Memo for `lookupEmlx`: successful directory listings and walk results, by key. */
export type EmlxLookupCache = Map<string, string[]>;

export const createEmlxLookupCache = (): EmlxLookupCache => new Map();

const memo = (cache: EmlxLookupCache | undefined, key: string, fn: () => string[]): string[] => {
  if (!cache) return fn();
  let value = cache.get(key);
  if (!value) {
    value = fn();
    cache.set(key, value);
  }
  return value;
};

/**
 * Why a lookup failed, so the caller can say something true.
 *
 * `permission` matters because the obvious probe lies: `existsSync` is
 * stat-based and SUCCEEDS on a TCC-protected path, while `readdirSync` and
 * `readFileSync` return EPERM. Without Full Disk Access we therefore get past
 * the directory check and die on the first read — which is a different problem
 * from a path that is simply not there, and needs a different sentence.
 */
export type EmlxLookup =
  | { found: true; path: string; partial: boolean }
  | {
      found: false;
      reason: "no-mailbox-dir" | "no-message-file" | "permission";
      /** The `.mbox` directories the mailbox name resolved to. */
      mailboxDirs: string[];
      /** Concrete paths we looked for the message file at. */
      probed: string[];
    };

/**
 * Find a message file. Derive first (a few `existsSync` calls, microseconds),
 * then scan the mailbox's `Messages/` directories, then give up so the caller
 * can fall back to asking Mail directly.
 *
 * The mailbox name is resolved to a directory rather than joined onto the
 * account root, because providers nest: a Gmail account keeps its special
 * mailboxes under `[Gmail].mbox/`, so `All Mail` is not at
 * `<account>/All Mail.mbox` and the flat join found nothing — which took the
 * whole message-file lane out on those accounts without ever saying so.
 */
export const lookupEmlx = (opts: LocateMessageOptions): EmlxLookup => {
  const search = new MailboxSearch(opts.rowid, opts.cache);

  // Fast path: the mailbox name spells its own directory. A flat `INBOX` costs
  // one stat and no walk at all, exactly as it did before nesting was handled.
  const derived = derivedMailboxDir(opts.accountDirectory, opts.mailbox);
  if (isDirectory(derived)) {
    const hit = search.in(derived);
    if (hit) return hit;
  }

  /*
   * Fallback: find the directory by name. A ref carries only a bare leaf, so
   * `All Mail` has to be located inside whatever container holds it, and more
   * than one container may hold that name. Try each; the one holding this rowid
   * is the answer, which settles the ambiguity against the message that
   * actually exists rather than by guessing at the name.
   */
  const mboxDirs = memo(opts.cache, `mbox\0${opts.accountDirectory}\0${opts.mailbox}`, () =>
    resolveMailboxDirs(opts.accountDirectory, opts.mailbox),
  ).filter((d) => d !== derived);
  for (const mboxDir of mboxDirs) {
    const hit = search.in(mboxDir);
    if (hit) return hit;
  }

  const searched = [...(isDirectory(derived) ? [derived] : []), ...mboxDirs];
  if (searched.length === 0) {
    // Nothing resolved, but "not there" and "not allowed to look" are different
    // answers: without Full Disk Access the walk's readdirs all fail silently.
    let reason: "no-mailbox-dir" | "permission" = "no-mailbox-dir";
    try {
      readdirSync(opts.accountDirectory);
    } catch (err) {
      if (isPermissionError(err)) reason = "permission";
    }
    return { found: false, reason, mailboxDirs: [], probed: [derived] };
  }

  return {
    found: false,
    reason: search.denied ? "permission" : "no-message-file",
    mailboxDirs: searched,
    probed: search.probed,
  };
};

/** Looks for one rowid inside a `.mbox` directory, remembering where it looked. */
class MailboxSearch {
  readonly probed: string[] = [];
  denied = false;
  readonly #relative: string;
  readonly #names: string[];
  readonly #cache: EmlxLookupCache | undefined;

  constructor(rowid: number, cache?: EmlxLookupCache) {
    this.#relative = join("Data", shardPath(rowid), "Messages");
    this.#names = [`${rowid}.emlx`, `${rowid}.partial.emlx`];
    this.#cache = cache;
  }

  in(mboxDir: string): Extract<EmlxLookup, { found: true }> | null {
    const key = `ls\0${mboxDir}`;
    let inner = this.#cache?.get(key);
    if (!inner) {
      try {
        inner = readdirSync(mboxDir).filter((d) => !d.startsWith("."));
      } catch (err) {
        // Not cached, so a denial is reported by every lookup that meets it.
        if (isPermissionError(err)) this.denied = true;
        return null;
      }
      this.#cache?.set(key, inner);
    }

    // Fast path: the derived shard.
    for (const uuid of inner) {
      for (const name of this.#names) {
        const candidate = join(mboxDir, uuid, this.#relative, name);
        this.probed.push(candidate);
        if (existsSync(candidate)) return foundAt(candidate, name);
      }
    }

    // Slow path. Kept even though the derivation hits reliably today, because it
    // is what stops a future layout change from taking the body lane out entirely.
    for (const uuid of inner) {
      const dataRoot = join(mboxDir, uuid, "Data");
      for (const dir of memo(this.#cache, `data\0${dataRoot}`, () =>
        findMessagesDirs(dataRoot, 0),
      )) {
        for (const name of this.#names) {
          const candidate = join(dir, name);
          if (existsSync(candidate)) return foundAt(candidate, name);
        }
      }
    }
    return null;
  }
}

const foundAt = (path: string, name: string): Extract<EmlxLookup, { found: true }> => ({
  found: true,
  path,
  partial: name.includes(".partial."),
});

/** The `path | null` shape most callers want. See `lookupEmlx` for the reason. */
export const locateEmlx = (
  opts: LocateMessageOptions,
): { path: string; partial: boolean } | null => {
  const found = lookupEmlx(opts);
  return found.found ? { path: found.path, partial: found.partial } : null;
};

// ─── mailbox name → on-disk directory ────────────────────────────────────────

/** Depth cap for the `.mbox` walk. Matches `findMessagesDirs`. */
const MAX_MBOX_DEPTH = 6;

/** `[Gmail]/All Mail` -> `<account>/[Gmail].mbox/All Mail.mbox`. */
const derivedMailboxDir = (accountDirectory: string, mailbox: string): string =>
  join(accountDirectory, ...mailbox.split("/").map((segment) => `${segment}.mbox`));

/**
 * Resolve a mailbox name to every `.mbox` directory that could be it.
 *
 * This is the inverse of the ladder `MailboxMap.resolveMailboxName` and the JXA
 * `resolveMailbox` walk (exact, `[Gmail]/`-stripped, final segment, then
 * case-insensitive): those take a path and find a mailbox Mail knows about,
 * this takes the bare leaf name that survives into a ref and finds the nested
 * container holding it.
 *
 * Deliberately generic rather than special-casing `[Gmail]`: Exchange and other
 * providers nest too, and a Gmail label `Work/Projects` lands two levels deep as
 * `Work.mbox/Projects.mbox`.
 */
export const resolveMailboxDirs = (accountDirectory: string, mailbox: string): string[] => {
  // The name may spell its own path: a flat `INBOX.mbox`, or an explicit
  // `[Gmail]/All Mail`. That goes first, but it does not end the search — a flat
  // `Archive.mbox` existing does not prove this message is in it rather than in
  // a nested one of the same name, and the caller settles that by rowid.
  const derived = derivedMailboxDir(accountDirectory, mailbox);
  const first = isDirectory(derived) ? [derived] : [];

  const candidates = mailboxNameCandidates(mailbox);
  const exact: string[] = [];
  const insensitive: string[] = [];
  const lowered = candidates.map((c) => c.toLowerCase());

  // Breadth-first so shallower matches are offered before deeper ones. Only
  // `.mbox` entries are ever opened, so the walk never descends into `Data/` —
  // that is what keeps this to tens of small readdirs instead of a scan over
  // every message shard in the account.
  let frontier = [accountDirectory];
  for (let depth = 0; depth < MAX_MBOX_DEPTH && frontier.length > 0; depth += 1) {
    const next: string[] = [];
    for (const dir of frontier) {
      for (const entry of safeReaddir(dir)) {
        if (!entry.endsWith(".mbox") || entry.startsWith(".")) continue;
        const full = join(dir, entry);
        if (!isDirectory(full)) continue;
        const name = basename(entry, ".mbox");
        if (candidates.includes(name)) exact.push(full);
        else if (lowered.includes(name.toLowerCase())) insensitive.push(full);
        // Recurse regardless: a mailbox can be both a match and a container.
        next.push(full);
      }
    }
    frontier = next;
  }

  return [...new Set([...first, ...exact, ...insensitive])];
};

/** Exact, `[Gmail]/`-stripped, then final segment — the shared ladder's names. */
const mailboxNameCandidates = (mailbox: string): string[] => {
  const candidates = [mailbox];
  if (mailbox.startsWith("[Gmail]/")) candidates.push(mailbox.slice(8));
  if (mailbox.includes("/")) {
    const last = mailbox.split("/").pop();
    if (last) candidates.push(last);
  }
  return candidates;
};

const isDirectory = (path: string): boolean => {
  try {
    return statSync(path).isDirectory();
  } catch {
    return false;
  }
};

const isPermissionError = (err: unknown): boolean => {
  const code = (err as { code?: string } | null)?.code;
  return code === "EPERM" || code === "EACCES";
};

/** Depth-limited walk for `Messages/` directories under a Data root. */
const findMessagesDirs = (root: string, depth: number): string[] => {
  if (depth > 6) return [];
  let entries: string[];
  try {
    entries = readdirSync(root);
  } catch {
    return [];
  }
  const found: string[] = [];
  for (const entry of entries) {
    const full = join(root, entry);
    let isDir = false;
    try {
      isDir = statSync(full).isDirectory();
    } catch {
      continue;
    }
    if (!isDir) continue;
    if (entry === "Messages") found.push(full);
    else found.push(...findMessagesDirs(full, depth + 1));
  }
  return found;
};

/** Split the container into its MIME payload, using the length prefix. */
export const splitEmlx = (buf: Buffer): Buffer => {
  const newline = buf.indexOf(0x0a);
  if (newline === -1) return buf;
  const declared = Number.parseInt(buf.subarray(0, newline).toString("ascii").trim(), 10);
  const start = newline + 1;
  if (!Number.isFinite(declared) || declared <= 0) return buf.subarray(start);
  // Trust the prefix, but never read past the end of the file.
  return buf.subarray(start, Math.min(start + declared, buf.length));
};

export const readEmlx = (
  path: string,
  opts: { maxBodyBytes: number; partial?: boolean; rowid?: number },
): ParsedMessage => {
  const stat = statSync(path);
  if (stat.size > MAX_FILE_BYTES) {
    throw new PreconditionError(
      `Message file is ${stat.size} bytes, above the ${MAX_FILE_BYTES}-byte ceiling. ` +
        `Use apple_mail_list_attachments to see what is in it.`,
      { path, sizeBytes: stat.size },
    );
  }

  const mime = splitEmlx(readFileSync(path));
  const root: MimePart = parsePart(mime);
  const picked = bestBody(root);

  const { body, truncated } = truncateUtf8Body(picked.text, opts.maxBodyBytes);

  /*
   * Reconcile the parsed attachment list against the disk.
   *
   * Mail almost always moves attachment bodies out to a sidecar tree — on a
   * real store, none of the sampled attachments were inline — so the parse
   * alone cannot say how big an attachment is or whether it can be fetched.
   * `X-Apple-Content-Length` is not the answer either: it records the
   * BASE64-ENCODED length, so a 164156-byte PDF advertises 224634.
   *
   * Statting the sidecar gives the exact size and, more importantly, tells the
   * caller whether the bytes are on disk, or apple_mail_save_attachment will
   * have to ask Mail to download them.
   */
  const parts = attachmentParts(root);
  const attachments = listAttachments(root).map((a, at) => {
    const part = parts[at];
    if (a.inline || !part) return { ...a, retrievable: a.inline };
    const sidecar = locateSidecar(path, opts.rowid ?? -1, root, part);
    if (!sidecar) return { ...a, sizeBytes: null, retrievable: false };
    try {
      return { ...a, sizeBytes: statSync(sidecar).size, retrievable: true };
    } catch {
      return { ...a, sizeBytes: null, retrievable: false };
    }
  });

  return {
    headers: summaryHeaders(root),
    body,
    bodyFrom: picked.from,
    attachments,
    truncated,
    sizeBytes: stat.size,
    path,
    partial: opts.partial ?? path.includes(".partial."),
  };
};

/**
 * Body text only, for the scan lane — no attachment reconciliation.
 *
 * `readEmlx` stats every attachment's sidecar to answer `retrievable`, which is
 * exactly right when a caller asked for one message and exactly wrong when the
 * caller is walking two thousand of them looking for a word. Scanning pays the
 * MIME parse, which is what finds the text, and nothing else.
 *
 * Reading is capped at `maxBytes` from the front of the file rather than the
 * whole thing. Measured on a real store the mean message is 52 KB and 79% of
 * those bytes are base64 that no text search would ever match; the text parts
 * of a MIME message sit ahead of its attachments, so the cap trades a tail no
 * scan wants for a per-file cost the scan pays on every candidate.
 *
 * Returns null rather than throwing. A scan over thousands of files will meet
 * an unreadable one, and one bad file must not take out the query — the caller
 * counts these and reports them instead.
 */
export const readEmlxBodyText = (path: string, opts: { maxBytes: number }): string | null => {
  try {
    const stat = statSync(path);
    if (stat.size > MAX_FILE_BYTES) return null;
    const fd = openSync(path, "r");
    try {
      const want = Math.min(stat.size, opts.maxBytes);
      const buf = Buffer.alloc(want);
      readSync(fd, buf, 0, want, 0);
      const mime = splitEmlx(buf);
      const picked = bestBody(parsePart(mime));
      return picked.text;
    } finally {
      closeSync(fd);
    }
  } catch {
    return null;
  }
};

export type SourcePage = {
  source: string;
  totalBytes: number;
  truncated: boolean;
  /** Where the next page starts, in bytes. Pass it back as `offset`. */
  nextOffset: number;
};

/**
 * One page of a UTF-8 message, in bytes, never cut inside a character.
 *
 * Both source lanes page through this, so an offset names the same place
 * whether the bytes came from the `.emlx` file or from Mail. Each page is
 * decoded on its own, so a boundary inside a multibyte character turned both
 * halves into U+FFFD and the pages no longer joined back into the message.
 * Both ends therefore back off to the start of the character they land in
 * (a UTF-8 character has at most three continuation bytes), and `nextOffset`
 * carries the adjusted end, so paging by it reassembles the source exactly.
 * A page can come back up to three bytes short of `maxBytes` for that reason.
 */
export const pageUtf8 = (buf: Buffer, offset: number, maxBytes: number): SourcePage =>
  pageWindow(buf, 0, buf.length, offset, maxBytes);

/**
 * The bytes `pageWindow` looks at for one page: three before `offset` (the
 * start's back-off) through the byte at `offset + maxBytes` (the end's
 * continuation test), clamped to `[0, length]`.
 */
const pageSpan = (
  length: number,
  offset: number,
  maxBytes: number,
): { from: number; to: number } => {
  const to = Math.min(length, offset + maxBytes + 1);
  return { from: Math.min(Math.max(0, offset - 3), to), to };
};

/**
 * `pageUtf8` over a window of a longer byte sequence: `window[0]` is byte
 * `base` of a sequence `length` bytes long. The window must cover `pageSpan`,
 * which is every byte the back-off reads and every byte the page returns, so
 * the file lane can page without holding the whole message.
 */
const pageWindow = (
  window: Buffer,
  base: number,
  length: number,
  offset: number,
  maxBytes: number,
): SourcePage => {
  const byteAt = (i: number): number => window[i - base] ?? 0;
  const startOf = (at: number): number => {
    let i = Math.min(at, length);
    for (let n = 0; n < 3 && i > 0 && i < length; n++) {
      if ((byteAt(i) & 0xc0) !== 0x80) break;
      i--;
    }
    return i;
  };
  const start = startOf(offset);
  // A page too small to hold the character it starts on still has to move.
  let end = startOf(offset + maxBytes);
  if (end <= start) end = Math.min(length, offset + maxBytes);
  return {
    source: window.subarray(start - base, end - base).toString("utf8"),
    totalBytes: length,
    truncated: end < length,
    nextOffset: end,
  };
};

/** Read `length` bytes at `position`, looping over short reads; stops at EOF. */
const readAt = (fd: number, position: number, length: number): Buffer => {
  const buf = Buffer.alloc(length);
  let filled = 0;
  while (filled < length) {
    const n = readSync(fd, buf, filled, length - filled, position + filled);
    if (n === 0) break;
    filled += n;
  }
  return filled === length ? buf : buf.subarray(0, filled);
};

/** How much of the length-prefix line `readEmlxSource` parses; a real one is a few digits. */
const PREFIX_PARSE_BYTES = 4096;

/**
 * Where `splitEmlx` would put the MIME payload, found with positional reads.
 *
 * Same rules: no newline anywhere means the whole file is the payload; a
 * prefix that is not a positive number means everything after the first
 * newline; otherwise the declared length, never past the end of the file.
 * Only the first `PREFIX_PARSE_BYTES` of the prefix line are parsed.
 */
const emlxPayloadSpan = (fd: number, size: number): { start: number; end: number } => {
  const CHUNK = 4096;
  let head: Buffer | null = null;
  let newline = -1;
  for (let at = 0; at < size; at += CHUNK) {
    const chunk = readAt(fd, at, Math.min(CHUNK, size - at));
    if (chunk.length === 0) break;
    head ??= chunk;
    const i = chunk.indexOf(0x0a);
    if (i !== -1) {
      newline = at + i;
      break;
    }
  }
  if (newline === -1 || head === null) return { start: 0, end: size };
  const prefix = head.subarray(0, Math.min(newline, PREFIX_PARSE_BYTES, head.length));
  const declared = Number.parseInt(prefix.toString("ascii").trim(), 10);
  const start = newline + 1;
  if (!Number.isFinite(declared) || declared <= 0) return { start, end: size };
  return { start, end: Math.min(start + declared, size) };
};

/**
 * Raw RFC 5322 source, for header forensics. Capped and offsettable.
 *
 * Reads only the length prefix and the page asked for (plus the few bytes
 * either side that keep a cut off a character), so paging a 20 MB message
 * costs one page of memory, not the file. Offsets count from the start of the
 * MIME payload, as `pageUtf8` over `splitEmlx` did.
 */
export const readEmlxSource = (
  path: string,
  opts: { offset: number; maxBytes: number },
): SourcePage => {
  const fd = openSync(path, "r");
  try {
    const { start, end } = emlxPayloadSpan(fd, fstatSync(fd).size);
    const length = end - start;
    const span = pageSpan(length, opts.offset, opts.maxBytes);
    const window = readAt(fd, start + span.from, span.to - span.from);
    // A file that shrank under us reads short: page what is really there.
    const actual = span.from + window.length < span.to ? span.from + window.length : length;
    return pageWindow(window, span.from, actual, opts.offset, opts.maxBytes);
  } finally {
    closeSync(fd);
  }
};

/**
 * Cut text to at most `maxBytes` of UTF-8, never inside a character, with the
 * same explicit marker for both file and AppleScript reads.
 */
export const truncateUtf8Body = (
  text: string,
  maxBytes: number,
): { body: string; truncated: boolean } => {
  const length = Buffer.byteLength(text, "utf8");
  if (length <= maxBytes) return { body: text, truncated: false };
  // Buffer.write stops before a partial UTF-8 character.
  const prefix = Buffer.alloc(maxBytes);
  const written = prefix.write(text, "utf8");
  const cut = prefix.toString("utf8", 0, written);
  return { body: `${cut}\n\n[truncated: ${length} bytes total]`, truncated: true };
};

// ─── attachment extraction ───────────────────────────────────────────────────

const walkParts = (part: MimePart, visit: (p: MimePart) => void): void => {
  visit(part);
  for (const child of part.parts) walkParts(child, visit);
};

/**
 * Pull one attachment's bytes out of a message.
 *
 * For a normal `.emlx` the bytes are in the MIME part. For a `.partial.emlx`
 * Apple has moved them into a sibling `Attachments/<rowid>/<part>/<filename>`
 * tree, so we go looking there instead — which is why an attachment can be
 * listed with a name and type but report a size of zero.
 */
export const extractAttachment = (
  emlxPath: string,
  filename: string,
  rowid: number,
): { bytes: Buffer; from: "inline" | "sidecar" } => {
  const root = parsePart(splitEmlx(readFileSync(emlxPath)));

  let match: MimePart | null = null;
  const names: string[] = [];
  walkParts(root, (p) => {
    if (p.filename === null) return;
    names.push(p.filename);
    if (!match && sameAttachmentName(p.filename, filename)) match = p;
  });
  if (!match) {
    // The names come from the same parse the list tools report, so what this
    // offers is always a name this lookup accepts.
    const listed = names.length > 0 ? `It lists: ${names.join(", ")}.` : "It lists none.";
    throw new PreconditionError(`No attachment named "${filename}" in this message. ${listed}`);
  }

  // The same test listAttachments uses. `length > 0` let the delimiter
  // whitespace a stripped part keeps pass as the attachment, so save wrote a
  // 3-byte file and reported success without ever looking at the sidecar.
  const inline = partBytes(match);
  if (hasContent(inline)) return { bytes: inline, from: "inline" };

  // The stripped case — which is the NORMAL one, not an edge case: on a real
  // mail store none of the sampled attachments were inline. Mail moves the
  // bytes to an `Attachments/<rowid>/<part>/<filename>` tree.
  //
  // We search for that tree rather than deriving its path. The message lives at
  // a variable depth (the shard is the digits of rowid/1000, so 5607 nests one
  // level and 198577 nests three), which is precisely what a fixed number of
  // `..` hops got wrong.
  const hit = locateSidecar(emlxPath, rowid, root, match);
  if (hit) return { bytes: readFileSync(hit), from: "sidecar" };

  throw new AttachmentNotStoredError(
    `The attachment "${filename}" is not stored locally. Either it was never downloaded, or ` +
      `this account caches headers only — apple_mail_diagnostics reports the caching policy ` +
      `per account.`,
    { emlxPath, rowid },
  );
};

/**
 * Find an attachment's sidecar file.
 *
 * We search for the `Attachments/<rowid>/` tree rather than deriving its path.
 * The message sits at a variable depth — the shard is the digits of rowid/1000,
 * so 5607 nests one level and 198577 nests three — which is exactly what a
 * fixed number of `..` hops got wrong.
 *
 * Under it each file is in a folder named after its part's number, and the name
 * alone settles it only while one part has it: two pasted screenshots are both
 * `image.png`. Then the number decides, and only when every such folder is one
 * of those parts' numbers. Null otherwise: the wrong file, given as this one, is
 * worse than none, since a rebuilt draft replaces the original.
 */
export const locateSidecar = (
  emlxPath: string,
  rowid: number,
  root: MimePart,
  part: MimePart,
): string | null => {
  const { filename } = part;
  if (!filename) return null;
  const numbers = partNumbers(root);
  const namesakes = attachmentParts(root).filter(
    (p) => p.filename !== null && sameAttachmentName(p.filename, filename),
  );
  let dir = dirname(emlxPath);
  for (let depth = 0; depth < 12; depth += 1) {
    const tree = join(dir, "Attachments", String(rowid));
    if (existsSync(tree)) {
      const found = findNamedFiles(tree, filename, 0);
      if (namesakes.length > 1) {
        const folderOf = (path: string) => relative(tree, path).split(sep)[0];
        const known = new Set(namesakes.map((p) => numbers.get(p)));
        if (found.length > 0 && !found.every((path) => known.has(folderOf(path)))) return null;
        const own = found.find((path) => folderOf(path) === numbers.get(part));
        if (own) return own;
      } else if (found[0]) return found[0];
    }
    const parent = dirname(dir);
    if (parent === dir) break;
    dir = parent;
  }
  return null;
};

/** Every file of this name anywhere under `root`. Depth-limited; the tree is shallow. */
const findNamedFiles = (root: string, filename: string, depth: number): string[] => {
  if (depth > 4) return [];
  const found: string[] = [];
  for (const entry of safeReaddir(root)) {
    const full = join(root, entry);
    if (sameAttachmentName(entry, filename)) {
      found.push(full);
      continue;
    }
    try {
      if (statSync(full).isDirectory()) found.push(...findNamedFiles(full, filename, depth + 1));
    } catch {
      // Raced with Mail, or unreadable. Keep looking.
    }
  }
  return found;
};

const safeReaddir = (dir: string): string[] => {
  try {
    return readdirSync(dir);
  } catch {
    return [];
  }
};
