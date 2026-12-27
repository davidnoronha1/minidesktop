import type { Font as FontkitFont } from "fontkit";
import { fileName, fileUrl, launchFiles } from "../../md-shared/ui/files";
import { summarizeCharacters, type CharacterSummary } from "./unicode";

export interface VectorPoint {
  x: number;
  y: number;
}

export interface VectorSegment {
  x1: number;
  y1: number;
  x2: number;
  y2: number;
}

export interface VectorOutline {
  pathD: string;
  width: number;
  ascent: number;
  descent: number;
  unitsPerEm: number;
  contours: number;
  onCurve: VectorPoint[];
  offCurve: VectorPoint[];
  handles: VectorSegment[];
  advances: number[];
}

export function layoutVectorText(
  font: FontkitFont,
  text: string,
  letterSpacingEm = 0,
  variation?: Record<string, number>
): VectorOutline | null {
  if (!text) return null;
  let active = font;
  if (variation && Object.keys(variation).length > 0 && Object.keys(font.variationAxes ?? {}).length > 0) {
    try {
      active = font.getVariation(variation);
    } catch {
      active = font;
    }
  }

  let run;
  try {
    run = active.layout(text);
  } catch {
    return null;
  }

  const unitsPerEm = active.unitsPerEm || 1000;
  const ascent = active.ascent ?? Math.round(unitsPerEm * 0.8);
  const descent = active.descent ?? Math.round(-unitsPerEm * 0.2);
  const extraAdvance = letterSpacingEm * unitsPerEm;

  const parts: string[] = [];
  const onCurve: VectorPoint[] = [];
  const offCurve: VectorPoint[] = [];
  const handles: VectorSegment[] = [];
  const advances: number[] = [];
  let contours = 0;

  let penX = 0;
  let penY = 0;
  const r = (n: number) => Math.round(n * 100) / 100;

  for (let i = 0; i < run.glyphs.length; i++) {
    const glyph = run.glyphs[i];
    const pos = run.positions[i];
    const ox = penX + (pos?.xOffset ?? 0);
    const oy = penY + (pos?.yOffset ?? 0);
    const isBitmapOrColor = glyph.type === "SBIX" || glyph.type === "COLR";
    const commands = isBitmapOrColor ? [] : glyph.path?.commands ?? [];

    let curX = ox;
    let curY = oy;
    let startX = ox;
    let startY = oy;

    for (const cmd of commands) {
      const a = cmd.args;
      switch (cmd.command) {
        case "moveTo": {
          const x = ox + a[0];
          const y = -(oy + a[1]);
          parts.push(`M${r(x)} ${r(y)}`);
          onCurve.push({ x, y });
          curX = x;
          curY = y;
          startX = x;
          startY = y;
          contours++;
          break;
        }
        case "lineTo": {
          const x = ox + a[0];
          const y = -(oy + a[1]);
          parts.push(`L${r(x)} ${r(y)}`);
          onCurve.push({ x, y });
          curX = x;
          curY = y;
          break;
        }
        case "quadraticCurveTo": {
          const cpx = ox + a[0];
          const cpy = -(oy + a[1]);
          const x = ox + a[2];
          const y = -(oy + a[3]);
          parts.push(`Q${r(cpx)} ${r(cpy)} ${r(x)} ${r(y)}`);
          offCurve.push({ x: cpx, y: cpy });
          onCurve.push({ x, y });
          handles.push({ x1: curX, y1: curY, x2: cpx, y2: cpy });
          handles.push({ x1: cpx, y1: cpy, x2: x, y2: y });
          curX = x;
          curY = y;
          break;
        }
        case "bezierCurveTo": {
          const cp1x = ox + a[0];
          const cp1y = -(oy + a[1]);
          const cp2x = ox + a[2];
          const cp2y = -(oy + a[3]);
          const x = ox + a[4];
          const y = -(oy + a[5]);
          parts.push(`C${r(cp1x)} ${r(cp1y)} ${r(cp2x)} ${r(cp2y)} ${r(x)} ${r(y)}`);
          offCurve.push({ x: cp1x, y: cp1y }, { x: cp2x, y: cp2y });
          onCurve.push({ x, y });
          handles.push({ x1: curX, y1: curY, x2: cp1x, y2: cp1y });
          handles.push({ x1: x, y1: y, x2: cp2x, y2: cp2y });
          curX = x;
          curY = y;
          break;
        }
        case "closePath": {
          parts.push("Z");
          curX = startX;
          curY = startY;
          break;
        }
      }
    }

    penX += (pos?.xAdvance ?? 0) + (i < run.glyphs.length - 1 ? extraAdvance : 0);
    penY += pos?.yAdvance ?? 0;
    advances.push(penX);
  }

  return {
    pathD: parts.join(""),
    width: Math.max(penX, 1),
    ascent,
    descent,
    unitsPerEm,
    contours,
    onCurve,
    offCurve,
    handles,
    advances,
  };
}

export interface Axis {
  tag: string;
  name: string;
  min: number;
  max: number;
  default: number;
}

export interface FontMetrics {
  unitsPerEm: number;
  ascent: number;
  descent: number;
  lineGap: number;
  capHeight: number;
  xHeight: number;
}

export interface NamedVariation {
  name: string;
  settings: Record<string, number>;
}

export interface FontMeta {
  format: string;
  weightClass: number;
  italic: boolean;
  oblique: boolean;
  isColorFont: boolean;
  numGlyphs: number;
  metrics: FontMetrics;
  axes: Axis[];
  namedVariations: NamedVariation[];
  availableFeatures: string[];
  characters: CharacterSummary;
}

export interface FontEntry {
  id: string;
  name: string;
  style: string;
  source: string;
  axes?: Axis[];
  weight?: number;
  italic?: boolean;
  read: () => Promise<ArrayBuffer>;
}

export interface Family {
  name: string;
  faces: FontEntry[];
}

export const WEIGHT_STOPS = [100, 200, 300, 400, 500, 600, 700, 800, 900] as const;

const WEIGHT_LABELS: Record<number, string> = {
  100: "Thin",
  200: "ExtraLight",
  300: "Light",
  400: "Regular",
  500: "Medium",
  600: "SemiBold",
  700: "Bold",
  800: "ExtraBold",
  900: "Black",
};

export function weightLabel(weight: number): string {
  const rounded = Math.round(weight / 100) * 100;
  return WEIGHT_LABELS[Math.min(900, Math.max(100, rounded))] ?? `${weight}`;
}

export function styleToWeight(style: string): number {
  const s = style.toLowerCase().replace(/[\s_-]+/g, "");
  if (/thin|hairline/.test(s)) return 100;
  if (/extralight|ultralight/.test(s)) return 200;
  if (/light/.test(s)) return 300;
  if (/medium/.test(s)) return 500;
  if (/semibold|demibold/.test(s)) return 600;
  if (/extrabold|ultrabold/.test(s)) return 800;
  if (/black|heavy|extrablack|ultrablack/.test(s)) return 900;
  if (/bold/.test(s)) return 700;
  return 400;
}

export function isItalicStyle(style: string): boolean {
  return /italic|oblique/i.test(style);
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
  return fonts.map((font) => {
    const named = faceName(font.family || font.fullName, font.style || "Regular");
    return {
      id: font.postscriptName,
      ...named,
      weight: styleToWeight(named.style),
      italic: isItalicStyle(named.style),
      source: font.fullName,
      read: async () => (await font.blob()).arrayBuffer(),
    };
  });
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
    faces.sort((a, b) =>
      styleRank(a.style) - styleRank(b.style) ||
      (a.weight ?? styleToWeight(a.style)) - (b.weight ?? styleToWeight(b.style)) ||
      a.style.localeCompare(b.style)
    );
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

  const os2 = font["OS/2"];
  const rawWeight = os2?.usWeightClass;
  const weightClass = rawWeight && rawWeight >= 1 && rawWeight <= 1000
    ? rawWeight
    : styleToWeight(font.subfamilyName || "");
  const italic = Boolean(os2?.fsSelection?.italic);
  const oblique = Boolean(os2?.fsSelection?.oblique);
  const unitsPerEm = font.unitsPerEm || 1000;
  const ascent = font.ascent ?? Math.round(unitsPerEm * 0.8);
  const descent = font.descent ?? Math.round(-unitsPerEm * 0.2);
  const capHeight = font.capHeight || os2?.capHeight || Math.round(ascent * 0.88);
  const xHeight = font.xHeight || os2?.xHeight || Math.round(capHeight * 0.72);

  const namedVariations: NamedVariation[] = [];
  for (const [name, settings] of Object.entries(font.namedVariations ?? {})) {
    if (settings) namedVariations.push({ name, settings });
  }
  namedVariations.sort((a, b) => (a.settings.wght ?? 400) - (b.settings.wght ?? 400));

  const isColorFont = Boolean(font.COLR || font.CPAL);

  const meta: FontMeta = {
    format: font.type,
    weightClass,
    italic,
    oblique,
    isColorFont,
    numGlyphs: font.numGlyphs ?? 0,
    metrics: { unitsPerEm, ascent, descent, lineGap: font.lineGap ?? 0, capHeight, xHeight },
    axes,
    namedVariations,
    availableFeatures: Array.from(new Set(font.availableFeatures ?? [])).sort(),
    characters: summarizeCharacters(font.characterSet ?? []),
  };

  return { family: font.familyName, style: font.subfamilyName, axes, meta, font };
}

function faceDescriptors(weight: number, italic: boolean, oblique: boolean, axes: Axis[]): FontFaceDescriptors {
  const wght = axes.find((axis) => axis.tag === "wght");
  return {
    weight: wght ? `${wght.min} ${wght.max}` : `${Math.round(Math.min(1000, Math.max(1, weight)))}`,
    style: italic ? "italic" : oblique ? "oblique" : "normal",
  };
}

export async function loadFace(entry: FontEntry, family: string, detail: boolean): Promise<{
  face: FontFace;
  axes: Axis[];
  meta?: FontMeta;
  outlineFont?: FontkitFont;
}> {
  const fallbackWeight = entry.weight ?? styleToWeight(entry.style);
  const fallbackItalic = entry.italic ?? isItalicStyle(entry.style);
  const fallbackDescriptors = faceDescriptors(fallbackWeight, fallbackItalic, false, entry.axes ?? []);

  // Keep browsing cheap. Read local font bytes only for the selected specimen
  // or when Chromium cannot resolve the PostScript name directly.
  if (!entry.axes && !detail) {
    const local = new FontFace(family, `local(${CSS.escape(entry.id)})`, fallbackDescriptors);
    const face = await local.load().catch(() => null);
    if (face) return { face, axes: [] };
  }

  try {
    const bytes = await entry.read();
    const info = detail || !entry.axes ? await metadata(bytes, entry.id).catch(() => undefined) : undefined;
    const axes = info?.axes ?? entry.axes ?? [];
    const descriptors = info?.meta
      ? faceDescriptors(info.meta.weightClass, info.meta.italic, info.meta.oblique, axes)
      : fallbackDescriptors;
    const face = await new FontFace(family, bytes, descriptors).load();
    return { face, axes, meta: info?.meta, outlineFont: detail ? info?.font : undefined };
  } catch (error) {
    if (entry.axes || !detail) throw error;
    const face = await new FontFace(family, `local(${CSS.escape(entry.id)})`, fallbackDescriptors).load();
    return { face, axes: [] };
  }
}

export interface LoadedFamilyFace {
  entry: FontEntry;
  face: FontFace;
  weight: number;
  italic: boolean;
  wghtAxis?: Axis;
}

export async function loadFamilyFaces(
  faces: FontEntry[],
  family: string,
  italic: boolean
): Promise<LoadedFamilyFace[]> {
  const matching = faces.filter((entry) => (entry.italic ?? isItalicStyle(entry.style)) === italic);
  const targets = matching.length > 0 ? matching : faces;
  const loaded = await Promise.all(targets.map(async (entry): Promise<LoadedFamilyFace | null> => {
    const weight = entry.weight ?? styleToWeight(entry.style);
    const faceItalic = entry.italic ?? isItalicStyle(entry.style);
    const wghtAxis = entry.axes?.find((axis) => axis.tag === "wght");
    const descriptors = faceDescriptors(weight, faceItalic, false, entry.axes ?? []);
    if (!entry.axes) {
      const local = await new FontFace(family, `local(${CSS.escape(entry.id)})`, descriptors).load().catch(() => null);
      if (local) return { entry, face: local, weight, italic: faceItalic, wghtAxis };
    }
    const bytes = await entry.read().catch(() => null);
    if (!bytes) return null;
    const loadedFace = await new FontFace(family, bytes, descriptors).load().catch(() => null);
    if (!loadedFace) return null;
    return { entry, face: loadedFace, weight, italic: faceItalic, wghtAxis };
  }));
  return loaded.filter((item): item is LoadedFamilyFace => item !== null);
}

let fileId = 0;
async function fileEntry(source: string, read: () => Promise<ArrayBuffer>): Promise<FontEntry> {
  const id = `file-${++fileId}`;
  const info = await read().then((bytes) => metadata(bytes)).catch(() => undefined);
  const base = source.replace(/\.(ttf|otf|woff2?)$/i, "");
  const named = faceName(info?.family || base, info?.style || "Regular");
  return {
    id, source, read,
    ...named,
    weight: info?.meta.weightClass ?? styleToWeight(named.style),
    italic: info?.meta.italic || info?.meta.oblique || isItalicStyle(named.style),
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
