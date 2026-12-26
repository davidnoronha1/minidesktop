import { fileName, fileUrl, launchFiles } from "../../md-shared/ui/files";

export interface Axis {
  tag: string;
  name: string;
  min: number;
  max: number;
  default: number;
}

export interface FontEntry {
  id: string;
  name: string;
  style: string;
  source: string;
  axes?: Axis[];
  read: () => Promise<ArrayBuffer>;
}

export interface Family {
  name: string;
  faces: FontEntry[];
}

interface LocalFont {
  family: string;
  fullName: string;
  style: string;
  postscriptName: string;
  blob: () => Promise<Blob>;
}

export const queryLocalFonts = (window as Window & {
  queryLocalFonts?: () => Promise<LocalFont[]>;
}).queryLocalFonts?.bind(window);

// Older name tables often put the weight or width in the family name.
// Only fold recognized style suffixes, so e.g. Sans Mono stays its own family.
const styleSuffix = /[\s_-]+((?:(?:extra|ultra|semi|demi)[\s_-]*)?(?:thin|light|regular|normal|book|medium|bold|black|heavy|condensed|expanded|narrow|italic|oblique))$/i;

function faceName(family: string, style: string) {
  const suffixes: string[] = [];
  let name = family.trim();
  for (let match = name.match(styleSuffix); match && match.index; match = name.match(styleSuffix)) {
    suffixes.unshift(match[1]);
    name = name.slice(0, match.index);
  }
  const prefix = suffixes.join(" ");
  if (!prefix || style.toLowerCase().startsWith(prefix.toLowerCase())) return { name, style };
  return { name, style: /^(regular|normal|book)$/i.test(style) ? prefix : `${prefix} ${style}` };
}

export async function installedFonts(): Promise<FontEntry[]> {
  const fonts = await queryLocalFonts?.() ?? [];
  return fonts.map((font) => ({
    id: font.postscriptName,
    ...faceName(font.family || font.fullName, font.style || "Regular"),
    source: font.fullName,
    read: async () => (await font.blob()).arrayBuffer(),
  }));
}

function styleRank(style: string) {
  if (/^(regular|book|normal)$/i.test(style)) return 0;
  if (/^(italic|oblique)$/i.test(style)) return 1;
  if (/^bold/i.test(style)) return 2;
  return 3;
}

export function groupFamilies(entries: FontEntry[]) {
  const families = new Map<string, Family>();
  for (const face of entries) {
    const key = face.name.toLowerCase();
    const family = families.get(key) ?? { name: face.name, faces: [] };
    family.faces.push(face);
    families.set(key, family);
  }
  for (const { faces } of families.values()) {
    faces.sort((a, b) => styleRank(a.style) - styleRank(b.style) || a.style.localeCompare(b.style));
  }
  return [...families.values()].sort((a, b) => a.name.localeCompare(b.name));
}

async function metadata(bytes: ArrayBuffer, postscriptName?: string) {
  const { create } = await import("fontkit");
  const parsed = create(new Uint8Array(bytes));
  const font = "fonts" in parsed ? parsed.getFont(postscriptName ?? "") : parsed;
  if (!font) return;
  const axes: Axis[] = [];
  for (const [tag, axis] of Object.entries(font.variationAxes)) {
    if (axis && axis.min < axis.max && /^[A-Za-z0-9 ]{4}$/.test(tag)) {
      axes.push({ ...axis, tag, name: axis.name || tag });
    }
  }
  return { family: font.familyName, style: font.subfamilyName, axes };
}

export async function loadFace(entry: FontEntry, family: string, detail: boolean) {
  // Keep browsing cheap. Read local font bytes only for the selected specimen
  // or when Chromium cannot resolve the PostScript name directly.
  if (!entry.axes && !detail) {
    const local = new FontFace(family, `local(${CSS.escape(entry.id)})`);
    const face = await local.load().catch(() => null);
    if (face) return { face, axes: [] };
  }
  try {
    const bytes = await entry.read();
    const face = await new FontFace(family, bytes).load();
    if (!entry.axes && detail) {
      const info = await metadata(bytes, entry.id).catch(() => undefined);
      return { face, axes: info?.axes ?? [] };
    }
    return { face, axes: entry.axes ?? [] };
  } catch (error) {
    if (entry.axes || !detail) throw error;
    const face = await new FontFace(family, `local(${CSS.escape(entry.id)})`).load();
    return { face, axes: [] };
  }
}

let fileId = 0;
async function fileEntry(source: string, read: () => Promise<ArrayBuffer>): Promise<FontEntry> {
  const id = `file-${++fileId}`;
  const info = await read().then((bytes) => metadata(bytes)).catch(() => undefined);
  const base = source.replace(/\.(ttf|otf|woff2?)$/i, "");
  return {
    id, source, read,
    ...faceName(info?.family || base, info?.style || "Regular"),
    axes: info?.axes ?? [],
  };
}

export function pickedFonts(files: Iterable<File>) {
  return Promise.all(Array.from(files, (file) => fileEntry(file.name, () => file.arrayBuffer())));
}

export function launchedFonts() {
  return Promise.all(launchFiles().map((file) => fileEntry(fileName(file), async () => {
    const response = await fetch(fileUrl(file));
    if (!response.ok) throw new Error(`Could not read font (${response.status})`);
    return response.arrayBuffer();
  })));
}
