import { describe, expect, it } from "vitest";

import {
  bestBody,
  decodeCharset,
  decodeEncodedWords,
  headerFilename,
  headerParam,
  htmlToText,
  listAttachments,
  parseHeaders,
  parsePart,
  partText,
  summaryHeaders,
} from "../src/client/mime.js";

const crlf = (s: string) => s.replaceAll("\n", "\r\n");

describe("RFC 2047 headers", () => {
  it("decodes base64 encoded words", () => {
    expect(decodeEncodedWords("=?UTF-8?B?RmFjdHVyZSA1NzUz?=")).toBe("Facture 5753");
  });

  it("decodes quoted-printable encoded words, with _ as space", () => {
    expect(decodeEncodedWords("=?UTF-8?Q?Votre_facture_=C3=A0_payer?=")).toBe(
      "Votre facture à payer",
    );
  });

  it("joins adjacent encoded words without inserting a space", () => {
    // The RFC says whitespace *between* encoded words is not part of the text.
    expect(decodeEncodedWords("=?UTF-8?Q?Domaine?= =?UTF-8?Q?_M=C3=A9lusine?=")).toBe(
      "Domaine Mélusine",
    );
  });

  it("keeps surrounding plain text intact", () => {
    expect(decodeEncodedWords("Re: =?UTF-8?B?SGVsbG8=?= (urgent)")).toBe("Re: Hello (urgent)");
  });

  it("leaves an unencoded header alone", () => {
    expect(decodeEncodedWords("Just a subject")).toBe("Just a subject");
  });

  it("survives an unknown charset instead of losing the text", () => {
    expect(decodeCharset(Buffer.from("hello"), "x-made-up")).toBe("hello");
  });

  it("decodes iso-8859-1", () => {
    expect(decodeCharset(Buffer.from([0x63, 0x61, 0x66, 0xe9]), "iso-8859-1")).toBe("café");
  });
});

describe("header parsing", () => {
  it("unfolds continuation lines", () => {
    const headers = parseHeaders(crlf("Subject: a very\n  long subject\nFrom: x@y.com"));
    expect(headers.find((h) => h.name === "Subject")?.value).toBe("a very long subject");
    expect(headers).toHaveLength(2);
  });

  it("extracts quoted and bare parameters", () => {
    expect(headerParam('multipart/mixed; boundary="abc123"', "boundary")).toBe("abc123");
    expect(headerParam("text/plain; charset=utf-8", "charset")).toBe("utf-8");
    expect(headerParam("text/plain", "charset")).toBeNull();
  });
});

describe("attachment filenames", () => {
  /**
   * A filename is the one MIME parameter that routinely is not ASCII, and it
   * has two encodings. Neither was handled: the RFC 2231 form returned null, so
   * an accented attachment was reported as having no filename at all — shown as
   * unretrievable and impossible to save — and the RFC 2047 form came back
   * verbatim, so saving it wrote a file literally named `=?utf-8?Q?...?=`.
   */
  it("decodes the RFC 2231 extended form", () => {
    expect(headerFilename(`attachment; filename*=UTF-8''r%C3%A9sum%C3%A9.pdf`, null)).toBe(
      "résumé.pdf",
    );
  });

  it("decodes an RFC 2047 encoded word in a plain parameter", () => {
    expect(headerFilename(`attachment; filename="=?utf-8?Q?r=C3=A9sum=C3=A9=2Epdf?="`, null)).toBe(
      "résumé.pdf",
    );
  });

  it("joins RFC 2231 continuations, charset from the first segment only", () => {
    const header = `attachment; filename*0*=UTF-8''a%20very; filename*1*=%20long%20n%C3%A5me.txt`;
    expect(headerFilename(header, null)).toBe("a very long nåme.txt");
  });

  /** A continuation without its own star is literal text, `%` included. */
  it("does not percent-decode an unstarred continuation", () => {
    expect(headerFilename(`attachment; filename*0="100%"; filename*1=" off.txt"`, null)).toBe(
      "100% off.txt",
    );
  });

  it("honours a charset that is not UTF-8", () => {
    expect(headerFilename(`attachment; filename*=iso-8859-1''caf%E9.txt`, null)).toBe("café.txt");
  });

  it("still reads a plain quoted filename", () => {
    expect(headerFilename(`attachment; filename="notes.pdf"`, null)).toBe("notes.pdf");
  });

  it("falls back to the content-type name parameter", () => {
    expect(headerFilename(null, `image/png; name="=?utf-8?B?w6l0w6kucG5n?="`)).toBe("été.png");
  });

  it("prefers the extended form when a part carries both", () => {
    // Mailers emit an ASCII-mangled `filename` beside the real `filename*` for
    // clients that predate RFC 2231. The starred one is the true name.
    const header = `attachment; filename="resume.pdf"; filename*=UTF-8''r%C3%A9sum%C3%A9.pdf`;
    expect(headerFilename(header, null)).toBe("résumé.pdf");
  });

  it("is null when there is no filename anywhere", () => {
    expect(headerFilename(`inline`, `text/plain; charset=utf-8`)).toBeNull();
  });

  /**
   * The live repro (Open-Xchange, 2017): RFC 2231 continuations WITHOUT the
   * encoding star, whose joined text is one RFC 2047 encoded word, split in the
   * middle. Joining them is not the end of it: unstarred continuations are just a
   * plain value cut up, so the encoded word in it still has to be decoded.
   */
  it("decodes an encoded word split across unstarred continuations", () => {
    const disposition = crlf(
      [
        "ATTACHMENT;",
        '\tfilename*0="=?UTF-8?Q?COF01_ind-_plan_ing=C3=A9nieur_b=C3=A9ton_du_28.02.201";',
        '\tfilename*1="7.pdf?="',
      ].join("\n"),
    );
    const [header] = parseHeaders(`Content-Disposition: ${disposition}`);
    expect(headerFilename(header!.value, null)).toBe(
      "COF01 ind- plan ingénieur béton du 28.02.2017.pdf",
    );
  });

  it("decodes the same split word in the content-type name", () => {
    const contentType =
      'APPLICATION/PDF; name*0="=?UTF-8?Q?ing=C3=A9nieur_b=C3=A9ton_du_28.02.201"; name*1="7.pdf?="';
    expect(headerFilename(null, contentType)).toBe("ingénieur béton du 28.02.2017.pdf");
  });

  /** A starred segment is RFC 2231 encoding, and only that: `=?` there is literal. */
  it("does not RFC 2047-decode starred continuations", () => {
    const header = `attachment; filename*0*=UTF-8''%3D%3Fx%3F; filename*1*=Q%3Fy%3F%3D.txt`;
    expect(headerFilename(header, null)).toBe("=?x?Q?y?=.txt");
  });

  it("joins adjacent encoded words, dropping the whitespace between them", () => {
    const header = `attachment; filename="=?UTF-8?Q?plan_ing=C3=A9?= =?UTF-8?B?bmlldXIucGRm?="`;
    expect(headerFilename(header, null)).toBe("plan ingénieur.pdf");
  });

  it("decodes encoded words folded onto a second header line", () => {
    const [header] = parseHeaders(
      crlf(
        'Content-Disposition: attachment;\n filename="=?UTF-8?Q?b=C3=A9ton?=\n =?UTF-8?Q?.pdf?="',
      ),
    );
    expect(headerFilename(header!.value, null)).toBe("béton.pdf");
  });

  it("decodes ISO-8859-1 and Windows-1252 encoded words", () => {
    expect(headerFilename(`attachment; filename="=?ISO-8859-1?Q?caf=E9.txt?="`, null)).toBe(
      "café.txt",
    );
    // 0x80 is € in Windows-1252 and a control character in ISO-8859-1.
    expect(headerFilename(`attachment; filename="=?windows-1252?Q?100=80.txt?="`, null)).toBe(
      "100€.txt",
    );
  });

  it("prefers filename* over an encoded-word filename", () => {
    const header = `attachment; filename="=?UTF-8?Q?wrong.pdf?="; filename*=UTF-8''right.pdf`;
    expect(headerFilename(header, null)).toBe("right.pdf");
  });
});

describe("bodies", () => {
  it("decodes quoted-printable", () => {
    const part = parsePart(
      Buffer.from(
        crlf(
          "Content-Type: text/plain; charset=utf-8\nContent-Transfer-Encoding: quoted-printable\n\nCaf=C3=A9 =\nau lait",
        ),
      ),
    );
    expect(partText(part)).toBe("Café au lait");
  });

  it("decodes base64", () => {
    const payload = Buffer.from("Hello, body", "utf8").toString("base64");
    const part = parsePart(
      Buffer.from(
        crlf(`Content-Type: text/plain\nContent-Transfer-Encoding: base64\n\n${payload}`),
      ),
    );
    expect(partText(part)).toBe("Hello, body");
  });

  it("prefers text/plain over text/html in a multipart/alternative", () => {
    const raw = crlf(
      [
        'Content-Type: multipart/alternative; boundary="B"',
        "",
        "--B",
        "Content-Type: text/plain",
        "",
        "the plain one",
        "--B",
        "Content-Type: text/html",
        "",
        "<p>the html one</p>",
        "--B--",
      ].join("\n"),
    );
    const picked = bestBody(parsePart(Buffer.from(raw)));
    expect(picked.from).toBe("text/plain");
    expect(picked.text).toBe("the plain one");
  });

  it("keeps the first paragraph of a part that has no headers", () => {
    // RFC 2046: a part that starts with a blank line has no headers, and is plain text.
    const raw = crlf(
      [
        'Content-Type: multipart/mixed; boundary="B"',
        "",
        "--B",
        "",
        "First paragraph.",
        "",
        "Second paragraph.",
        "--B--",
      ].join("\n"),
    );
    const picked = bestBody(parsePart(Buffer.from(raw)));
    expect(picked.from).toBe("text/plain");
    expect(picked.text).toBe(crlf("First paragraph.\n\nSecond paragraph."));
  });

  it("still reads headers a sender put after a stray blank line", () => {
    const html = Buffer.from("<p>Hello</p>").toString("base64");
    const raw = crlf(
      [
        'Content-Type: multipart/mixed; boundary="B"',
        "",
        "--B",
        "",
        "Content-Type: text/html",
        "Content-Transfer-Encoding: base64",
        "",
        html,
        "--B--",
      ].join("\n"),
    );
    expect(bestBody(parsePart(Buffer.from(raw)))).toMatchObject({
      from: "text/html",
      text: "Hello",
    });
  });

  it("falls back to html converted to text", () => {
    const raw = crlf(
      [
        'Content-Type: multipart/alternative; boundary="B"',
        "",
        "--B",
        "Content-Type: text/html",
        "",
        "<h1>Hi</h1><p>There</p>",
        "--B--",
      ].join("\n"),
    );
    const picked = bestBody(parsePart(Buffer.from(raw)));
    expect(picked.from).toBe("text/html");
    expect(picked.text).toBe("Hi\nThere");
  });

  it("returns none when there is no readable part", () => {
    const part = parsePart(Buffer.from(crlf("Content-Type: application/octet-stream\n\n ")));
    expect(bestBody(part).from).toBe("none");
  });
});

describe("html to text", () => {
  it("strips scripts and styles rather than dumping their contents", () => {
    expect(htmlToText("<style>p{color:red}</style><p>Only this</p>")).toBe("Only this");
    expect(htmlToText("<script>alert(1)</script><p>Only this</p>")).toBe("Only this");
  });

  it("turns breaks and blocks into newlines and decodes entities", () => {
    expect(htmlToText("<p>a</p><p>b</p>")).toBe("a\nb");
    expect(htmlToText("x&nbsp;&amp;&nbsp;y &#233;")).toBe("x & y é");
  });

  it("decodes hexadecimal and named entities, French ones included", () => {
    expect(
      htmlToText("L&#x2019;&eacute;t&eacute; &Agrave; 5&nbsp;&euro; &mdash; &apos;ok&apos;"),
    ).toBe("L\u2019été À 5 € \u2014 'ok'");
  });

  it("decodes each entity once, so text that spells one stays as written", () => {
    expect(htmlToText("<p>write &amp;lt; for &lt;, and &amp;#39; too</p>")).toBe(
      "write &lt; for <, and &#39; too",
    );
  });

  it("leaves a character reference no character has instead of failing the read", () => {
    expect(htmlToText("<p>a &#99999999; b &bogus; c</p>")).toBe("a &#99999999; b &bogus; c");
  });

  it("collapses runaway blank lines to a single paragraph break", () => {
    expect(htmlToText("<p>a</p><br><br><br><p>b</p>")).toBe("a\n\nb");
  });

  it("drops an unterminated script or style block instead of leaking its source", () => {
    // The scan lane parses only the first maxBytes of a file, so a style block
    // routinely has no closing tag. The paired stripper then left the CSS behind
    // as text and a body search for "Helvetica" started matching mail that never
    // said it.
    expect(htmlToText("<p>hi</p><style>p{background:#fff;font-family:Helvetica}")).toBe("hi");
    expect(htmlToText("<p>hi</p><script>const a = 1; if (a < 2)")).toBe("hi");
  });

  it("drops a tag cut off mid-attribute", () => {
    expect(htmlToText('<p>hi</p><div class="quo')).toBe("hi");
  });
});

describe("attachments", () => {
  const withAttachment = crlf(
    [
      'Content-Type: multipart/mixed; boundary="M"',
      "Subject: =?UTF-8?B?SW52b2ljZQ==?=",
      "From: Billing <billing@example.com>",
      "",
      "--M",
      "Content-Type: text/plain",
      "",
      "See attached.",
      "--M",
      'Content-Type: application/pdf; name="invoice.pdf"',
      'Content-Disposition: attachment; filename="invoice.pdf"',
      "Content-Transfer-Encoding: base64",
      "",
      "JVBERi0=",
      "--M--",
    ].join("\n"),
  );

  it("lists them without returning their contents", () => {
    const found = listAttachments(parsePart(Buffer.from(withAttachment)));
    expect(found).toHaveLength(1);
    expect(found[0]).toMatchObject({
      filename: "invoice.pdf",
      contentType: "application/pdf",
      inline: true,
    });
  });

  it("does not treat the readable body as an attachment", () => {
    expect(bestBody(parsePart(Buffer.from(withAttachment))).text).toBe("See attached.");
  });

  it("reports the DECODED size, not the transfer-encoded length", () => {
    // "Hello, attachment" is 17 bytes; its base64 is 24. Reporting `raw.length`
    // would inflate every base64 attachment by roughly a third.
    const payload = Buffer.from("Hello, attachment", "utf8");
    const raw = crlf(
      [
        'Content-Type: multipart/mixed; boundary="M"',
        "",
        "--M",
        'Content-Type: application/octet-stream; name="a.bin"',
        'Content-Disposition: attachment; filename="a.bin"',
        "Content-Transfer-Encoding: base64",
        "",
        payload.toString("base64"),
        "--M--",
      ].join("\n"),
    );
    const found = listAttachments(parsePart(Buffer.from(raw)));
    expect(found[0]?.sizeBytes).toBe(payload.length);
    expect(found[0]?.inline).toBe(true);
  });

  /**
   * The shape observed on real mail: Mail moved the attachment to its sidecar
   * tree and left one byte of delimiter whitespace behind. The old `raw.length
   * > 0` test read that as a present, 1-byte attachment.
   */
  it("treats a part stripped to leftover whitespace as absent", () => {
    const stray = crlf(
      [
        'Content-Type: multipart/mixed; boundary="M"',
        "",
        "--M",
        'Content-Type: application/pdf; name="Facture_5753.pdf"',
        'Content-Disposition: attachment; filename="Facture_5753.pdf"',
        "",
        " ",
        "--M--",
      ].join("\n"),
    );
    const found = listAttachments(parsePart(Buffer.from(stray)));
    expect(found[0]).toMatchObject({
      filename: "Facture_5753.pdf",
      inline: false,
      sizeBytes: null,
    });
  });

  it("does not trust X-Apple-Content-Length as a byte size", () => {
    // That header is the BASE64-ENCODED length: a 164156-byte PDF advertises
    // 224634. The parser reports null and lets readEmlx stat the real file.
    const stripped = crlf(
      [
        'Content-Type: multipart/mixed; boundary="M"',
        "",
        "--M",
        'Content-Type: application/pdf; name="Facture_5753.pdf"',
        'Content-Disposition: attachment; filename="Facture_5753.pdf"',
        "X-Apple-Content-Length: 224634",
        "",
        " ",
        "--M--",
      ].join("\n"),
    );
    const found = listAttachments(parsePart(Buffer.from(stripped)));
    expect(found[0]?.sizeBytes).toBeNull();
    expect(found[0]?.inline).toBe(false);
  });

  it("marks a stripped attachment as not inline", () => {
    const stripped = crlf(
      [
        'Content-Type: multipart/mixed; boundary="M"',
        "",
        "--M",
        'Content-Type: application/pdf; name="gone.pdf"',
        'Content-Disposition: attachment; filename="gone.pdf"',
        "",
        "--M--",
      ].join("\n"),
    );
    const found = listAttachments(parsePart(Buffer.from(stripped)))[0];
    expect(found?.inline).toBe(false);
    expect(found?.sizeBytes).toBeNull();
  });

  it("decodes the headers it surfaces", () => {
    const headers = summaryHeaders(parsePart(Buffer.from(withAttachment)));
    expect(headers.subject).toBe("Invoice");
    expect(headers.from).toBe("Billing <billing@example.com>");
  });
});

describe("body selection across containers", () => {
  it("keeps every text run in a multipart/mixed, not just the first", () => {
    // Pasting a screenshot mid-mail makes Mail emit text -> image -> text. Taking
    // the first text/plain and stopping dropped everything below the image, and
    // reported nothing wrong while doing it.
    const raw = crlf(
      [
        'Content-Type: multipart/mixed; boundary="OUTER"',
        "",
        "--OUTER",
        "Content-Type: text/plain",
        "",
        "First half of the mail.",
        "--OUTER",
        "Content-Type: image/png",
        'Content-Disposition: inline; filename="shot.png"',
        "",
        "xx",
        "--OUTER",
        "Content-Type: text/plain",
        "",
        "Second half, the PS and the sign-off.",
        "--OUTER--",
      ].join("\n"),
    );
    const picked = bestBody(parsePart(Buffer.from(raw)));
    expect(picked.from).toBe("text/plain");
    expect(picked.text).toBe(
      "First half of the mail.\n\n[image: shot.png]\n\nSecond half, the PS and the sign-off.",
    );
  });

  it("loses nothing below an inline image on the html lane either", () => {
    const raw = crlf(
      [
        'Content-Type: multipart/mixed; boundary="OUTER"',
        "",
        "--OUTER",
        "Content-Type: text/html",
        "",
        "<p>html first half</p>",
        "--OUTER",
        "Content-Type: image/png",
        'Content-Disposition: inline; filename="shot.png"',
        "",
        "xx",
        "--OUTER",
        "Content-Type: text/html",
        "",
        "<p>html second half</p>",
        "--OUTER--",
      ].join("\n"),
    );
    const picked = bestBody(parsePart(Buffer.from(raw)));
    expect(picked.from).toBe("text/html");
    expect(picked.text).toBe("html first half\n\n[image: shot.png]\n\nhtml second half");
  });

  it("trims a marker off the head as well as the tail", () => {
    // The tail case is covered by "does not treat the readable body as an
    // attachment". A file that arrives BEFORE the only text run must not push a
    // marker in front of the body either.
    const raw = crlf(
      [
        'Content-Type: multipart/mixed; boundary="M"',
        "",
        "--M",
        'Content-Type: application/pdf; name="invoice.pdf"',
        'Content-Disposition: attachment; filename="invoice.pdf"',
        "",
        "JVBERi0=",
        "--M",
        "Content-Type: text/plain",
        "",
        "See attached.",
        "--M--",
      ].join("\n"),
    );
    expect(bestBody(parsePart(Buffer.from(raw))).text).toBe("See attached.");
  });

  it("keeps a marker that is only interior once its subtree is spliced in", () => {
    // Inside the related part the image is a TAIL marker and would be trimmed.
    // At the root it sits between two text runs and has to survive, which is why
    // segments stay tagged until the top instead of being joined on the way up.
    const raw = crlf(
      [
        'Content-Type: multipart/mixed; boundary="OUTER"',
        "",
        "--OUTER",
        'Content-Type: multipart/related; boundary="INNER"',
        "",
        "--INNER",
        "Content-Type: text/html",
        "",
        "<p>see the shot</p>",
        "--INNER",
        "Content-Type: image/png",
        'Content-Disposition: inline; filename="shot.png"',
        "",
        "xx",
        "--INNER--",
        "--OUTER",
        "Content-Type: text/plain",
        "",
        "after",
        "--OUTER--",
      ].join("\n"),
    );
    expect(bestBody(parsePart(Buffer.from(raw))).text).toBe(
      "see the shot\n\n[image: shot.png]\n\nafter",
    );
  });

  it("still picks one rendering out of a multipart/alternative under a mixed", () => {
    // A flat "gather every text/plain" would get the interleaved case right and
    // this one wrong, emitting both competing renderings of the first run.
    const raw = crlf(
      [
        'Content-Type: multipart/mixed; boundary="OUTER"',
        "",
        "--OUTER",
        'Content-Type: multipart/alternative; boundary="INNER"',
        "",
        "--INNER",
        "Content-Type: text/plain",
        "",
        "run one plain",
        "--INNER",
        "Content-Type: text/html",
        "",
        "<p>run one html</p>",
        "--INNER--",
        "--OUTER",
        "Content-Type: text/plain",
        "",
        "run two",
        "--OUTER--",
      ].join("\n"),
    );
    const picked = bestBody(parsePart(Buffer.from(raw)));
    expect(picked.from).toBe("text/plain");
    expect(picked.text).toBe("run one plain\n\nrun two");
  });

  it("leaves Mail's own composer output on the plain alternative", () => {
    // docs/mail-compose.md: Mail emits alternative{ plain, mixed{ html, file,
    // html } }. The alternative rule picks the plain child, so the interleaved
    // html subtree is deliberately never rendered. Pinned so nobody later
    // "fixes" the alternative rule to prefer the richer branch.
    const raw = crlf(
      [
        'Content-Type: multipart/alternative; boundary="OUTER"',
        "",
        "--OUTER",
        "Content-Type: text/plain",
        "",
        "plain alternative",
        "--OUTER",
        'Content-Type: multipart/mixed; boundary="INNER"',
        "",
        "--INNER",
        "Content-Type: text/html",
        "",
        "<p>html first half</p>",
        "--INNER",
        "Content-Type: image/png",
        'Content-Disposition: inline; filename="probe.png"',
        "",
        "xx",
        "--INNER",
        "Content-Type: text/html",
        "",
        "<p>html second half</p>",
        "--INNER--",
        "--OUTER--",
      ].join("\n"),
    );
    const picked = bestBody(parsePart(Buffer.from(raw)));
    expect(picked.from).toBe("text/plain");
    expect(picked.text).toBe("plain alternative");
  });

  it("falls through an empty text/plain alternative to the html sibling", () => {
    // Senders do ship an empty plain alternative. Returning it reported
    // from: "text/plain" with an empty body and the real content one part away.
    const raw = crlf(
      [
        'Content-Type: multipart/alternative; boundary="A"',
        "",
        "--A",
        "Content-Type: text/plain",
        "",
        "",
        "--A",
        "Content-Type: text/html",
        "",
        "<p>the real content</p>",
        "--A--",
      ].join("\n"),
    );
    const picked = bestBody(parsePart(Buffer.from(raw)));
    expect(picked.from).toBe("text/html");
    expect(picked.text).toBe("the real content");
  });

  it("reports text/html when any run of a concatenation came from html", () => {
    // bodyFrom is the caller's only signal that the text went through the tag
    // stripper. Reporting the FIRST run's type would claim text/plain for a body
    // that is half derived, in one of these two orders.
    const shape = (first: string[], second: string[]) =>
      crlf(
        [
          'Content-Type: multipart/mixed; boundary="M"',
          "",
          "--M",
          ...first,
          "--M",
          ...second,
          "--M--",
        ].join("\n"),
      );
    const html = ["Content-Type: text/html", "", "<p>from html</p>"];
    const plain = ["Content-Type: text/plain", "", "from plain"];

    const htmlFirst = bestBody(parsePart(Buffer.from(shape(html, plain))));
    expect(htmlFirst.text).toBe("from html\n\nfrom plain");
    expect(htmlFirst.from).toBe("text/html");

    const plainFirst = bestBody(parsePart(Buffer.from(shape(plain, html))));
    expect(plainFirst.text).toBe("from plain\n\nfrom html");
    expect(plainFirst.from).toBe("text/html");
  });

  it("keeps a filename-bearing text part out of a body that has real text", () => {
    const raw = crlf(
      [
        'Content-Type: multipart/mixed; boundary="M"',
        "",
        "--M",
        "Content-Type: text/plain",
        "",
        "the actual body",
        "--M",
        'Content-Type: text/plain; name="notes.txt"',
        'Content-Disposition: attachment; filename="notes.txt"',
        "",
        "not the body",
        "--M--",
      ].join("\n"),
    );
    expect(bestBody(parsePart(Buffer.from(raw))).text).toBe("the actual body");
  });

  it("still reads a message whose only text part carries a filename", () => {
    // Aligning the attachment predicate is strictly more exclusive, so a lone
    // filename-bearing text part would go from readable to empty. Some senders
    // name the body part; losing the whole message to that is worse than the
    // notes.txt case above.
    const raw = crlf(
      'Content-Type: text/plain; charset=utf-8; name="mail.txt"\n\nthe whole message',
    );
    const picked = bestBody(parsePart(Buffer.from(raw)));
    expect(picked.from).toBe("text/plain");
    expect(picked.text).toBe("the whole message");
  });

  it("does not let a boundary match inside a longer one", () => {
    // "--B" also matches inside "--B2", which flattened the nested alternative
    // into the parent's sibling list. First-wins hid it; concatenating surfaced
    // it as the message text appearing twice, once plain and once from html.
    const raw = crlf(
      [
        'Content-Type: multipart/mixed; boundary="B"',
        "",
        "--B",
        "Content-Type: text/plain",
        "",
        "outer plain",
        "--B",
        'Content-Type: multipart/alternative; boundary="B2"',
        "",
        "--B2",
        "Content-Type: text/plain",
        "",
        "inner plain",
        "--B2",
        "Content-Type: text/html",
        "",
        "<p>inner html</p>",
        "--B2--",
        "--B--",
      ].join("\n"),
    );
    const root = parsePart(Buffer.from(raw));
    expect(root.parts).toHaveLength(2);
    expect(bestBody(root).text).toBe("outer plain\n\ninner plain");
  });

  it("does not split on a boundary that the body merely mentions", () => {
    const raw = crlf(
      [
        'Content-Type: multipart/mixed; boundary="B"',
        "",
        "--B",
        "Content-Type: text/plain",
        "",
        "the delimiter is --B by the way",
        "--B--",
      ].join("\n"),
    );
    expect(bestBody(parsePart(Buffer.from(raw))).text).toBe("the delimiter is --B by the way");
  });

  it("returns none for a multipart whose boundary never appears", () => {
    // The parser leaves parts empty and the whole body in raw. Dumping that raw
    // as text would surface delimiters and headers as if they were prose.
    const raw = crlf('Content-Type: multipart/mixed; boundary="NOPE"\n\nnot a part, just bytes\n');
    expect(bestBody(parsePart(Buffer.from(raw)))).toEqual({ text: "", from: "none" });
  });

  it("marks a forwarded message that carries no filename", () => {
    // message/rfc822 is a leaf here — the parser does not descend into it — so
    // without a marker a forwarded mail between two runs vanishes silently.
    const raw = crlf(
      [
        'Content-Type: multipart/mixed; boundary="M"',
        "",
        "--M",
        "Content-Type: text/plain",
        "",
        "see below",
        "--M",
        "Content-Type: message/rfc822",
        "Content-Disposition: inline",
        "",
        "From: someone@example.com",
        "",
        "the forwarded body",
        "--M",
        "Content-Type: text/plain",
        "",
        "thoughts?",
        "--M--",
      ].join("\n"),
    );
    expect(bestBody(parsePart(Buffer.from(raw))).text).toBe(
      "see below\n\n[attachment: message/rfc822]\n\nthoughts?",
    );
  });

  it("does not open a gap for an empty or whitespace-only run", () => {
    const raw = crlf(
      [
        'Content-Type: multipart/mixed; boundary="M"',
        "",
        "--M",
        "Content-Type: text/plain",
        "",
        "",
        "--M",
        "Content-Type: text/plain",
        "",
        "a",
        "--M",
        "Content-Type: text/plain",
        "",
        "   ",
        "--M",
        "Content-Type: text/plain",
        "",
        "b",
        "--M--",
      ].join("\n"),
    );
    expect(bestBody(parsePart(Buffer.from(raw))).text).toBe("a\n\nb");
  });

  it("separates two adjacent markers the same way it separates runs", () => {
    const raw = crlf(
      [
        'Content-Type: multipart/mixed; boundary="M"',
        "",
        "--M",
        "Content-Type: text/plain",
        "",
        "a",
        "--M",
        "Content-Type: image/png",
        'Content-Disposition: inline; filename="one.png"',
        "",
        "xx",
        "--M",
        "Content-Type: application/pdf",
        'Content-Disposition: inline; filename="two.pdf"',
        "",
        "xx",
        "--M",
        "Content-Type: text/plain",
        "",
        "b",
        "--M--",
      ].join("\n"),
    );
    expect(bestBody(parsePart(Buffer.from(raw))).text).toBe(
      "a\n\n[image: one.png]\n\n[attachment: two.pdf]\n\nb",
    );
  });
});
