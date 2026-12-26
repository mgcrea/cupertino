import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  realpathSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { afterEach, describe, expect, it } from "vitest";

import { MAX_UPLOAD_BYTES, mimeTypeOf, readUploads } from "../src/client/uploads.js";

/**
 * The server's half of attaching a file: what it agrees to read and send.
 *
 * `home` is a temp directory, so the ~/Library rule is exercised on a tree
 * this test made, never the developer's own.
 */
let home: string;
afterEach(() => rmSync(home, { recursive: true, force: true }));

const setup = () => {
  home = mkdtempSync(join(tmpdir(), "safari-uploads-"));
  const put = (rel: string, body: string | Buffer = "x") => {
    const path = join(home, rel);
    mkdirSync(join(path, ".."), { recursive: true });
    writeFileSync(path, body);
    return path;
  };
  return put;
};

const onDataVolume = (path: string) => `/System/Volumes/Data${realpathSync.native(path)}`;

describe("readUploads", () => {
  it("reads each file as name, type, date and base64 bytes", () => {
    const put = setup();
    const a = put("Documents/2019/Dépôt/bilan.pdf", "%PDF");
    const [file] = readUploads([a], { home });
    expect(file).toMatchObject({ name: "bilan.pdf", type: "application/pdf" });
    expect(Buffer.from(file!.data, "base64").toString()).toBe("%PDF");
    expect(file!.lastModified).toBeGreaterThan(0);
  });

  it("refuses a relative path", () => {
    setup();
    expect(() => readUploads(["bilan.pdf"], { home })).toThrow(/absolute/);
  });

  it("refuses a directory", () => {
    const put = setup();
    put("Documents/a.pdf");
    expect(() => readUploads([join(home, "Documents")], { home })).toThrow(/not a file/);
  });

  /**
   * The rule that matters: this server may hold Full Disk Access the agent
   * does not, and ~/Library is where the gated stores are.
   */
  it("refuses a file under ~/Library, and one reached through a link to it", () => {
    const put = setup();
    const chat = put("Library/Messages/chat.db");
    expect(() => readUploads([chat], { home })).toThrow(/~\/Library/);
    const link = join(home, "Documents-link.db");
    symlinkSync(chat, link);
    expect(() => readUploads([link], { home })).toThrow(/~\/Library/);
  });

  /**
   * Only where the volume ignores case, as a Mac's does: on a case-sensitive
   * one (the Linux CI runner) `library/` is simply another folder, and there
   * is no bypass to test.
   */
  it("refuses ~/Library spelled in another case, as APFS allows", (ctx) => {
    const put = setup();
    put("Library/Messages/chat.db");
    const lower = join(home, "library/messages/chat.db");
    if (!existsSync(lower)) ctx.skip();
    expect(() => readUploads([lower], { home })).toThrow(/~\/Library/);
  });

  /**
   * macOS mounts the data volume at /System/Volumes/Data and joins it to `/`
   * with firmlinks, which realpath does not follow: one file, two real paths.
   */
  it("refuses ~/Library spelled through the data volume, and allows iCloud Drive there", (ctx) => {
    const put = setup();
    const chat = onDataVolume(put("Library/Messages/chat.db"));
    const icloud = onDataVolume(put("Library/Mobile Documents/com~apple~CloudDocs/a.pdf"));
    if (!existsSync(chat)) ctx.skip();
    expect(() => readUploads([chat], { home })).toThrow(/~\/Library/);
    expect(readUploads([icloud], { home }).map((f) => f.name)).toEqual(["a.pdf"]);
  });

  it("allows iCloud Drive and File Provider folders under ~/Library", () => {
    const put = setup();
    const icloud = put("Library/Mobile Documents/com~apple~CloudDocs/a.pdf");
    const dropbox = put("Library/CloudStorage/Dropbox/b.pdf");
    expect(readUploads([icloud, dropbox], { home }).map((f) => f.name)).toEqual(["a.pdf", "b.pdf"]);
  });

  it("refuses the whole set when one file is missing", () => {
    const put = setup();
    const a = put("a.pdf");
    expect(() => readUploads([a, join(home, "gone.pdf")], { home })).toThrow(/gone\.pdf/);
  });

  it("refuses files over the size cap, together", () => {
    const put = setup();
    const half = Buffer.alloc(MAX_UPLOAD_BYTES / 2 + 1);
    const a = put("a.pdf", half);
    const b = put("b.pdf", half);
    expect(readUploads([a], { home })).toHaveLength(1);
    expect(() => readUploads([a, b], { home })).toThrow(/at most 10\.0 MB/);
  });

  it("gives an unknown extension no type, as a browser does", () => {
    expect(mimeTypeOf("/x/a.PDF")).toBe("application/pdf");
    expect(mimeTypeOf("/x/a.weird")).toBe("");
  });
});
