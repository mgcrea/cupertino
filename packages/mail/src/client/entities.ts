/**
 * HTML character references, decoded.
 *
 * One pass over the source, so text that spells an entity (`&amp;lt;`) comes out as it was
 * written rather than decoded twice, and a reference no character has is left as it is.
 */

/** The entities markup itself needs, and the ones Mail's own composer writes. */
export const MARKUP_ENTITIES: ReadonlyMap<string, string> = new Map([
  ["amp", "&"],
  ["lt", "<"],
  ["gt", ">"],
  ["quot", '"'],
  ["apos", "'"],
  ["nbsp", "\u00a0"],
]);

/** HTML 4's names for U+00A0 to U+00FF, in code point order. */
const LATIN_1 = (
  "nbsp iexcl cent pound curren yen brvbar sect uml copy ordf laquo not shy reg macr deg plusmn " +
  "sup2 sup3 acute micro para middot cedil sup1 ordm raquo frac14 frac12 frac34 iquest Agrave " +
  "Aacute Acirc Atilde Auml Aring AElig Ccedil Egrave Eacute Ecirc Euml Igrave Iacute Icirc Iuml " +
  "ETH Ntilde Ograve Oacute Ocirc Otilde Ouml times Oslash Ugrave Uacute Ucirc Uuml Yacute THORN " +
  "szlig agrave aacute acirc atilde auml aring aelig ccedil egrave eacute ecirc euml igrave iacute " +
  "icirc iuml eth ntilde ograve oacute ocirc otilde ouml divide oslash ugrave uacute ucirc uuml " +
  "yacute thorn yuml"
).split(" ");

/** What a mail body is read with: the names above, Latin-1 and common typography. */
export const READING_ENTITIES: ReadonlyMap<string, string> = new Map([
  ...LATIN_1.map((name, at): [string, string] => [name, String.fromCodePoint(0xa0 + at)]),
  ...MARKUP_ENTITIES,
  ["OElig", "\u0152"],
  ["oelig", "\u0153"],
  ["Yuml", "\u0178"],
  ["ensp", "\u2002"],
  ["emsp", "\u2003"],
  ["thinsp", "\u2009"],
  ["zwnj", "\u200c"],
  ["zwj", "\u200d"],
  ["ndash", "\u2013"],
  ["mdash", "\u2014"],
  ["lsquo", "\u2018"],
  ["rsquo", "\u2019"],
  ["sbquo", "\u201a"],
  ["ldquo", "\u201c"],
  ["rdquo", "\u201d"],
  ["bdquo", "\u201e"],
  ["bull", "\u2022"],
  ["hellip", "\u2026"],
  ["lsaquo", "\u2039"],
  ["rsaquo", "\u203a"],
  ["euro", "\u20ac"],
  ["trade", "\u2122"],
  ["larr", "\u2190"],
  ["rarr", "\u2192"],
]);

const ENTITY = /&(#x[0-9a-f]+|#\d+|[a-z]+\d*);/gi;

const decodeEntity = (whole: string, name: string, named: ReadonlyMap<string, string>): string => {
  if (name[0] === "#") {
    const code =
      name[1] === "x" || name[1] === "X"
        ? Number.parseInt(name.slice(2), 16)
        : Number.parseInt(name.slice(1), 10);
    return Number.isFinite(code) && code > 0 && code <= 0x10ffff
      ? String.fromCodePoint(code)
      : whole;
  }
  // As written first: `Eacute` and `eacute` are two letters. `&NBSP;` is one all the same.
  return named.get(name) ?? named.get(name.toLowerCase()) ?? whole;
};

/**
 * A run's text with its entities decoded, and where each of its UTF-16 units came from in the
 * run, so an edit can be spliced into the source and the rest of the run kept as it was.
 */
export const decodeEntities = (
  raw: string,
  named: ReadonlyMap<string, string>,
): { text: string; at: number[] } => {
  let text = "";
  const at: number[] = [];
  let cursor = 0;
  const copy = (end: number) => {
    for (; cursor < end; cursor += 1) {
      text += raw[cursor];
      at.push(cursor);
    }
  };
  for (const entity of raw.matchAll(ENTITY)) {
    const whole = entity[0];
    const decoded = decodeEntity(whole, entity[1] as string, named);
    copy(entity.index);
    if (decoded === whole) {
      copy(entity.index + whole.length);
      continue;
    }
    // Every unit of a decoded entity maps to its `&`; a match never ends inside one, since
    // matches are whole graphemes.
    for (let unit = 0; unit < decoded.length; unit += 1) at.push(entity.index);
    text += decoded;
    cursor = entity.index + whole.length;
  }
  copy(raw.length);
  at.push(raw.length);
  return { text, at };
};

/** The same decoding for text that is only read, where nothing needs the offsets. */
export const decodeEntityText = (raw: string, named: ReadonlyMap<string, string>): string =>
  raw.replaceAll(ENTITY, (whole: string, name: string) => decodeEntity(whole, name, named));
