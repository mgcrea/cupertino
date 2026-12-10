import { readFileSync, realpathSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { basename, extname, isAbsolute, join, sep } from "node:path";

import { PreconditionError } from "./errors.js";

/**
 * Files for a page's file field, read HERE because the page cannot read them.
 *
 * A content script has no way to reach the disk, and the file picker is
 * Safari's own window, out of the extension's reach. So the server reads each
 * file and the bytes travel with the `fill` command, base64, through the same
 * command file, native handler and poll as any other; the page builds `File`
 * objects from them and hands them to the input (see `attach` in `actions.js`).
 */

/** One file as the page receives it. */
export type Upload = {
  name: string;
  /** The MIME type a browser would give it, or "" when the extension says nothing. */
  type: string;
  /** Milliseconds since the epoch, as `File.lastModified` takes it. */
  lastModified: number;
  /** The bytes, base64. */
  data: string;
};

/**
 * The most a single fill may carry, all files together.
 *
 * The bytes cross four hops as JSON — a command file, the native handler, the
 * background worker, the page — and the handler's reply goes through Safari's
 * extension messaging, whose limits are not documented. 10 MiB (about 13.4 MB
 * once base64) covers the scanned PDFs and photos forms ask for; a larger file
 * is refused with its size rather than risked as a poll that never arrives.
 */
export const MAX_UPLOAD_BYTES = 10 * 1024 * 1024;

/** Most files one fill may carry. */
export const MAX_UPLOAD_FILES = 10;

/**
 * The types a page checks `accept` against, by extension.
 *
 * What Safari would report for a file chosen in its picker, for the documents
 * forms actually ask for. An extension not listed gets "", as in a browser,
 * and an `accept` written as `.ext` still matches it by name.
 */
const TYPES: Record<string, string> = {
  ".pdf": "application/pdf",
  ".png": "image/png",
  ".jpg": "image/jpeg",
  ".jpeg": "image/jpeg",
  ".gif": "image/gif",
  ".webp": "image/webp",
  ".heic": "image/heic",
  ".heif": "image/heif",
  ".tif": "image/tiff",
  ".tiff": "image/tiff",
  ".svg": "image/svg+xml",
  ".txt": "text/plain",
  ".md": "text/markdown",
  ".csv": "text/csv",
  ".html": "text/html",
  ".xml": "application/xml",
  ".json": "application/json",
  ".rtf": "application/rtf",
  ".zip": "application/zip",
  ".doc": "application/msword",
  ".docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
  ".xls": "application/vnd.ms-excel",
  ".xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
  ".ppt": "application/vnd.ms-powerpoint",
  ".pptx": "application/vnd.openxmlformats-officedocument.presentationml.presentation",
  ".odt": "application/vnd.oasis.opendocument.text",
  ".ods": "application/vnd.oasis.opendocument.spreadsheet",
  ".mp3": "audio/mpeg",
  ".m4a": "audio/mp4",
  ".wav": "audio/wav",
  ".mp4": "video/mp4",
  ".mov": "video/quicktime",
};

export const mimeTypeOf = (path: string): string => TYPES[extname(path).toLowerCase()] ?? "";

/**
 * Whether a resolved path is inside `~/Library` but outside the parts of it
 * that hold the person's own documents.
 *
 * `~/Library` is where the stores macOS gates behind Full Disk Access live —
 * Mail, Messages, Safari's history, Notes. This server may run with that
 * grant (it reads Safari's own files) while the agent calling it does not, and
 * a file field on any allowed website would then be a way to send one of those
 * stores out of the Mac. iCloud Drive and the File Provider folders (Dropbox,
 * Google Drive…) live under `~/Library` too and hold ordinary documents, so
 * they stay reachable.
 */
const isGatedLibraryPath = (resolved: string, home: string): boolean => {
  const library = join(home, "Library") + sep;
  if (!resolved.startsWith(library)) return false;
  const inside = resolved.slice(library.length);
  return !(inside.startsWith("Mobile Documents" + sep) || inside.startsWith("CloudStorage" + sep));
};

const mb = (n: number): string => `${(n / 1024 / 1024).toFixed(1)} MB`;

/**
 * The home directory as `realpathSync.native` spells paths under it.
 *
 * `.native`, here and for the files, because it returns the case on disk:
 * the JS `realpathSync` keeps the case it was given, and on a case-insensitive
 * volume `~/library/Messages` would then slip past a `~/Library` prefix. The file paths
 * are resolved before the ~/Library check, so the home they are compared
 * with must be too: a home reached through a symlink would otherwise never
 * prefix them, and the check would pass everything.
 */
const resolvedHome = (home: string): string => {
  try {
    return realpathSync.native(home);
  } catch {
    return home;
  }
};

/**
 * Read the files a fill attaches, refusing before anything is sent.
 *
 * Every check is made on all of them first, so a fill of three documents
 * where the third is missing sends none, rather than leaving the form with
 * two of them attached.
 */
export const readUploads = (
  paths: string[],
  opts: { home?: string | undefined } = {},
): Upload[] => {
  if (paths.length === 0) throw new PreconditionError("No files to attach: `files` is empty.");
  if (paths.length > MAX_UPLOAD_FILES) {
    throw new PreconditionError(
      `${paths.length} files given; one fill attaches at most ${MAX_UPLOAD_FILES}.`,
    );
  }
  const home = resolvedHome(opts.home ?? homedir());
  const found = paths.map((path) => {
    if (!isAbsolute(path)) {
      throw new PreconditionError(
        `"${path}" is not an absolute path. Pass the full path of each file, from "/".`,
      );
    }
    let resolved: string;
    let size: number;
    let mtimeMs: number;
    try {
      resolved = realpathSync.native(path);
      const stat = statSync(resolved);
      if (!stat.isFile()) {
        throw new PreconditionError(`"${path}" is not a file. Attach files one by one, by path.`);
      }
      size = stat.size;
      mtimeMs = stat.mtimeMs;
    } catch (error) {
      if (error instanceof PreconditionError) throw error;
      throw new PreconditionError(`Could not read "${path}": ${String(error)}`);
    }
    if (isGatedLibraryPath(resolved, home)) {
      throw new PreconditionError(
        `"${path}" is inside ~/Library, where macOS keeps the data of Mail, Messages, Safari and ` +
          `other apps. A file there is not attached to a web page from here. Copy the document ` +
          `somewhere else first if it really is one, such as Documents. (iCloud Drive, under ` +
          `~/Library/Mobile Documents, is allowed.)`,
      );
    }
    return { path, resolved, size, mtimeMs };
  });
  const total = found.reduce((sum, f) => sum + f.size, 0);
  if (total > MAX_UPLOAD_BYTES) {
    throw new PreconditionError(
      `These files come to ${mb(total)}; one fill carries at most ${mb(MAX_UPLOAD_BYTES)}. ` +
        (found.length > 1
          ? "Attach them one fill at a time if the field keeps what it already holds, or "
          : "") +
        "ask the person to drop the file onto the page themselves.",
    );
  }
  return found.map((f) => ({
    name: basename(f.path),
    type: mimeTypeOf(f.path),
    lastModified: Math.round(f.mtimeMs),
    data: readFileSync(f.resolved).toString("base64"),
  }));
};
