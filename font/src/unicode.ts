export type BlockCategory = "Latin" | "Scripts" | "Punctuation & Numbers" | "Symbols & Math" | "Emoji & Other";

export interface UnicodeBlockDef {
  start: number;
  end: number;
  name: string;
  category: BlockCategory;
}

export interface CharacterBlock {
  name: string;
  category: BlockCategory;
  start: number;
  end: number;
  rangeSize: number;
  codePoints: number[];
  preview: number[];
}

export interface CharacterSummary {
  total: number;
  blocks: CharacterBlock[];
  categories: BlockCategory[];
}

export const BLOCK_CATEGORIES: BlockCategory[] = [
  "Latin",
  "Scripts",
  "Punctuation & Numbers",
  "Symbols & Math",
  "Emoji & Other",
];

// Compact table of common Unicode blocks covering scripts, symbols, and emoji.
const UNICODE_BLOCKS: UnicodeBlockDef[] = [
  { start: 0x0020, end: 0x007e, name: "Basic Latin", category: "Latin" },
  { start: 0x00a0, end: 0x00ff, name: "Latin-1 Supplement", category: "Latin" },
  { start: 0x0100, end: 0x017f, name: "Latin Extended-A", category: "Latin" },
  { start: 0x0180, end: 0x024f, name: "Latin Extended-B", category: "Latin" },
  { start: 0x0250, end: 0x02af, name: "IPA Extensions", category: "Latin" },
  { start: 0x02b0, end: 0x02ff, name: "Spacing Modifier Letters", category: "Latin" },
  { start: 0x0300, end: 0x036f, name: "Combining Diacritical Marks", category: "Latin" },
  { start: 0x0370, end: 0x03ff, name: "Greek & Coptic", category: "Scripts" },
  { start: 0x0400, end: 0x04ff, name: "Cyrillic", category: "Scripts" },
  { start: 0x0500, end: 0x052f, name: "Cyrillic Supplement", category: "Scripts" },
  { start: 0x0530, end: 0x058f, name: "Armenian", category: "Scripts" },
  { start: 0x0590, end: 0x05ff, name: "Hebrew", category: "Scripts" },
  { start: 0x0600, end: 0x06ff, name: "Arabic", category: "Scripts" },
  { start: 0x0700, end: 0x074f, name: "Syriac", category: "Scripts" },
  { start: 0x0750, end: 0x077f, name: "Arabic Supplement", category: "Scripts" },
  { start: 0x0780, end: 0x07bf, name: "Thaana", category: "Scripts" },
  { start: 0x0900, end: 0x097f, name: "Devanagari", category: "Scripts" },
  { start: 0x0980, end: 0x09ff, name: "Bengali", category: "Scripts" },
  { start: 0x0a00, end: 0x0a7f, name: "Gurmukhi", category: "Scripts" },
  { start: 0x0a80, end: 0x0aff, name: "Gujarati", category: "Scripts" },
  { start: 0x0b00, end: 0x0b7f, name: "Oriya", category: "Scripts" },
  { start: 0x0b80, end: 0x0bff, name: "Tamil", category: "Scripts" },
  { start: 0x0c00, end: 0x0c7f, name: "Telugu", category: "Scripts" },
  { start: 0x0c80, end: 0x0cff, name: "Kannada", category: "Scripts" },
  { start: 0x0d00, end: 0x0d7f, name: "Malayalam", category: "Scripts" },
  { start: 0x0d80, end: 0x0dff, name: "Sinhala", category: "Scripts" },
  { start: 0x0e00, end: 0x0e7f, name: "Thai", category: "Scripts" },
  { start: 0x0e80, end: 0x0eff, name: "Lao", category: "Scripts" },
  { start: 0x0f00, end: 0x0fff, name: "Tibetan", category: "Scripts" },
  { start: 0x1000, end: 0x109f, name: "Myanmar", category: "Scripts" },
  { start: 0x10a0, end: 0x10ff, name: "Georgian", category: "Scripts" },
  { start: 0x1100, end: 0x11ff, name: "Hangul Jamo", category: "Scripts" },
  { start: 0x1200, end: 0x137f, name: "Ethiopic", category: "Scripts" },
  { start: 0x13a0, end: 0x13ff, name: "Cherokee", category: "Scripts" },
  { start: 0x1400, end: 0x167f, name: "Unified Canadian Aboriginal", category: "Scripts" },
  { start: 0x1680, end: 0x169f, name: "Ogham", category: "Scripts" },
  { start: 0x16a0, end: 0x16ff, name: "Runic", category: "Scripts" },
  { start: 0x1780, end: 0x17ff, name: "Khmer", category: "Scripts" },
  { start: 0x1800, end: 0x18af, name: "Mongolian", category: "Scripts" },
  { start: 0x1d00, end: 0x1d7f, name: "Phonetic Extensions", category: "Latin" },
  { start: 0x1d80, end: 0x1dbf, name: "Phonetic Extensions Supp.", category: "Latin" },
  { start: 0x1dc0, end: 0x1dff, name: "Combining Diacritical Supp.", category: "Latin" },
  { start: 0x1e00, end: 0x1eff, name: "Latin Extended Additional", category: "Latin" },
  { start: 0x1f00, end: 0x1fff, name: "Greek Extended", category: "Scripts" },
  { start: 0x2000, end: 0x206f, name: "General Punctuation", category: "Punctuation & Numbers" },
  { start: 0x2070, end: 0x209f, name: "Superscripts & Subscripts", category: "Punctuation & Numbers" },
  { start: 0x20a0, end: 0x20cf, name: "Currency Symbols", category: "Symbols & Math" },
  { start: 0x20d0, end: 0x20ff, name: "Combining Marks for Symbols", category: "Symbols & Math" },
  { start: 0x2100, end: 0x214f, name: "Letterlike Symbols", category: "Symbols & Math" },
  { start: 0x2150, end: 0x218f, name: "Number Forms", category: "Punctuation & Numbers" },
  { start: 0x2190, end: 0x21ff, name: "Arrows", category: "Symbols & Math" },
  { start: 0x2200, end: 0x22ff, name: "Mathematical Operators", category: "Symbols & Math" },
  { start: 0x2300, end: 0x23ff, name: "Miscellaneous Technical", category: "Symbols & Math" },
  { start: 0x2400, end: 0x243f, name: "Control Pictures", category: "Symbols & Math" },
  { start: 0x2460, end: 0x24ff, name: "Enclosed Alphanumerics", category: "Punctuation & Numbers" },
  { start: 0x2500, end: 0x257f, name: "Box Drawing", category: "Symbols & Math" },
  { start: 0x2580, end: 0x259f, name: "Block Elements", category: "Symbols & Math" },
  { start: 0x25a0, end: 0x25ff, name: "Geometric Shapes", category: "Symbols & Math" },
  { start: 0x2600, end: 0x26ff, name: "Miscellaneous Symbols", category: "Symbols & Math" },
  { start: 0x2700, end: 0x27bf, name: "Dingbats", category: "Emoji & Other" },
  { start: 0x27c0, end: 0x27ef, name: "Misc. Math Symbols-A", category: "Symbols & Math" },
  { start: 0x27f0, end: 0x27ff, name: "Supplemental Arrows-A", category: "Symbols & Math" },
  { start: 0x2800, end: 0x28ff, name: "Braille Patterns", category: "Emoji & Other" },
  { start: 0x2900, end: 0x297f, name: "Supplemental Arrows-B", category: "Symbols & Math" },
  { start: 0x2980, end: 0x29ff, name: "Misc. Math Symbols-B", category: "Symbols & Math" },
  { start: 0x2a00, end: 0x2aff, name: "Supplemental Math Operators", category: "Symbols & Math" },
  { start: 0x2b00, end: 0x2bff, name: "Misc. Symbols & Arrows", category: "Symbols & Math" },
  { start: 0x2c60, end: 0x2c7f, name: "Latin Extended-C", category: "Latin" },
  { start: 0x2e00, end: 0x2e7f, name: "Supplemental Punctuation", category: "Punctuation & Numbers" },
  { start: 0x2e80, end: 0x2eff, name: "CJK Radicals Supplement", category: "Scripts" },
  { start: 0x3000, end: 0x303f, name: "CJK Symbols & Punctuation", category: "Punctuation & Numbers" },
  { start: 0x3040, end: 0x309f, name: "Hiragana", category: "Scripts" },
  { start: 0x30a0, end: 0x30ff, name: "Katakana", category: "Scripts" },
  { start: 0x3100, end: 0x312f, name: "Bopomofo", category: "Scripts" },
  { start: 0x3130, end: 0x318f, name: "Hangul Compatibility Jamo", category: "Scripts" },
  { start: 0x3200, end: 0x32ff, name: "Enclosed CJK Letters", category: "Scripts" },
  { start: 0x3400, end: 0x4dbf, name: "CJK Unified Ext. A", category: "Scripts" },
  { start: 0x4e00, end: 0x9fff, name: "CJK Unified Ideographs", category: "Scripts" },
  { start: 0xa720, end: 0xa7ff, name: "Latin Extended-D", category: "Latin" },
  { start: 0xac00, end: 0xd7af, name: "Hangul Syllables", category: "Scripts" },
  { start: 0xe000, end: 0xf8ff, name: "Private Use Area", category: "Emoji & Other" },
  { start: 0xf900, end: 0xfaff, name: "CJK Compatibility Ideographs", category: "Scripts" },
  { start: 0xfb00, end: 0xfb4f, name: "Alphabetic Presentation Forms", category: "Latin" },
  { start: 0xfb50, end: 0xfdff, name: "Arabic Presentation Forms-A", category: "Scripts" },
  { start: 0xfe00, end: 0xfe0f, name: "Variation Selectors", category: "Emoji & Other" },
  { start: 0xfe70, end: 0xfeff, name: "Arabic Presentation Forms-B", category: "Scripts" },
  { start: 0xff00, end: 0xffef, name: "Halfwidth & Fullwidth Forms", category: "Punctuation & Numbers" },
  { start: 0xfff0, end: 0xffff, name: "Specials", category: "Emoji & Other" },
  { start: 0x1d400, end: 0x1d7ff, name: "Mathematical Alphanumeric", category: "Symbols & Math" },
  { start: 0x1f000, end: 0x1f0ff, name: "Playing Cards & Tiles", category: "Emoji & Other" },
  { start: 0x1f100, end: 0x1f1ff, name: "Enclosed Alphanumeric Supp.", category: "Emoji & Other" },
  { start: 0x1f300, end: 0x1f5ff, name: "Misc. Symbols & Pictographs", category: "Emoji & Other" },
  { start: 0x1f600, end: 0x1f64f, name: "Emoticons", category: "Emoji & Other" },
  { start: 0x1f680, end: 0x1f6ff, name: "Transport & Map Symbols", category: "Emoji & Other" },
  { start: 0x1f700, end: 0x1f77f, name: "Alchemical Symbols", category: "Emoji & Other" },
  { start: 0x1f780, end: 0x1f7ff, name: "Geometric Shapes Extended", category: "Symbols & Math" },
  { start: 0x1f900, end: 0x1f9ff, name: "Supplemental Symbols & Pictographs", category: "Emoji & Other" },
  { start: 0x1fa00, end: 0x1faff, name: "Symbols & Pictographs Ext.-A", category: "Emoji & Other" },
  { start: 0xf0000, end: 0xffffd, name: "Private Use Area-A", category: "Emoji & Other" },
  { start: 0x100000, end: 0x10fffd, name: "Private Use Area-B", category: "Emoji & Other" },
];

export function formatCodePoint(cp: number): string {
  return `U+${cp.toString(16).toUpperCase().padStart(4, "0")}`;
}

export function isControlCodePoint(cp: number): boolean {
  return cp < 0x20 || (cp >= 0x7f && cp <= 0x9f);
}

function findBlock(cp: number): UnicodeBlockDef | undefined {
  let lo = 0;
  let hi = UNICODE_BLOCKS.length - 1;
  while (lo <= hi) {
    const mid = (lo + hi) >> 1;
    const block = UNICODE_BLOCKS[mid];
    if (cp < block.start) hi = mid - 1;
    else if (cp > block.end) lo = mid + 1;
    else return block;
  }
  return undefined;
}

export function summarizeCharacters(rawCodePoints: number[]): CharacterSummary {
  const unique = Array.from(new Set(rawCodePoints))
    .filter((cp) => cp > 0 && cp <= 0x10ffff && !(cp >= 0xd800 && cp <= 0xdfff) && !isControlCodePoint(cp))
    .sort((a, b) => a - b);

  const grouped = new Map<string, CharacterBlock>();
  const other: number[] = [];

  for (const cp of unique) {
    const block = findBlock(cp);
    if (!block) {
      other.push(cp);
      continue;
    }
    let entry = grouped.get(block.name);
    if (!entry) {
      entry = {
        name: block.name,
        category: block.category,
        start: block.start,
        end: block.end,
        rangeSize: block.end - block.start + 1,
        codePoints: [],
        preview: [],
      };
      grouped.set(block.name, entry);
    }
    entry.codePoints.push(cp);
    if (entry.preview.length < 18 && cp !== 0x20 && cp !== 0xa0 && !isControlCodePoint(cp)) {
      entry.preview.push(cp);
    }
  }

  const blocks = [...grouped.values()];
  if (other.length > 0) {
    blocks.push({
      name: "Other Unicode",
      category: "Emoji & Other",
      start: other[0],
      end: other[other.length - 1],
      rangeSize: other.length,
      codePoints: other,
      preview: other.slice(0, 18),
    });
  }

  const categorySet = new Set(blocks.map((block) => block.category));
  return {
    total: unique.length,
    blocks,
    categories: BLOCK_CATEGORIES.filter((cat) => categorySet.has(cat)),
  };
}

export const SPECIMEN_SETS = [
  { id: "upper", label: "ABC", text: "ABCDEFGHIJKLMNOPQRSTUVWXYZ" },
  { id: "lower", label: "abc", text: "abcdefghijklmnopqrstuvwxyz" },
  { id: "digits", label: "0123", text: "0123456789" },
  { id: "punct", label: "!?&@", text: ".,:;!?—–“”‘’()[]{}@#$%&*+-=/" },
] as const;

export const DEFAULT_CUSTOM_TEXT = "Hamburgefontsiv";

export const CATEGORY_LABELS: Record<BlockCategory, string> = {
  "Latin": "Latin",
  "Scripts": "Scripts",
  "Punctuation & Numbers": "Punctuation",
  "Symbols & Math": "Symbols",
  "Emoji & Other": "Emoji & Other",
};
