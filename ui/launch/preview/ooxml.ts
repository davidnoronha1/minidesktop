// Pure-TypeScript, zero-dependency ZIP + OOXML parser for xlsx, docx, and pptx previews.
// Uses the browser's built-in DecompressionStream("deflate-raw") and DOMParser.

export interface ZipEntry {
  name: string;
  method: number;
  compSize: number;
  uncompSize: number;
  dataStart: number;
}

export interface ZipArchive {
  bytes: Uint8Array;
  entries: Map<string, ZipEntry>;
}

const MAX_ENTRY_BYTES = 16 * 1024 * 1024;
const MAX_XLSX_ROWS = 500;
const MAX_XLSX_COLS = 60;
const textDecoder = new TextDecoder("utf-8");

export function normalizeZipPath(path: string): string {
  const parts = path.replaceAll("\\", "/").split("/");
  const out: string[] = [];
  for (const part of parts) {
    if (!part || part === ".") continue;
    if (part === "..") out.pop();
    else out.push(part);
  }
  return out.join("/");
}

export function resolveRelPath(baseFile: string, target: string): string {
  if (target.startsWith("/")) return normalizeZipPath(target);
  const slash = baseFile.lastIndexOf("/");
  const dir = slash >= 0 ? baseFile.slice(0, slash + 1) : "";
  return normalizeZipPath(dir + target);
}

/** Parse ZIP End-of-Central-Directory and central directory headers. */
export function parseZip(bytes: Uint8Array): ZipArchive {
  if (bytes.length < 22) throw new Error("Invalid ZIP: file too short");
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const minOff = Math.max(0, bytes.length - 65557);
  let eocdOff = -1;
  for (let pos = bytes.length - 22; pos >= minOff; pos--) {
    if (view.getUint32(pos, true) === 0x06054b50) {
      eocdOff = pos;
      break;
    }
  }
  if (eocdOff < 0) throw new Error("Invalid ZIP: missing EOCD");

  const totalEntries = view.getUint16(eocdOff + 10, true);
  const cdSize = view.getUint32(eocdOff + 12, true);
  const cdOff = view.getUint32(eocdOff + 16, true);
  if (cdOff + cdSize > bytes.length) throw new Error("Invalid ZIP: truncated central directory");

  const entries = new Map<string, ZipEntry>();
  let cur = cdOff;
  for (let i = 0; i < totalEntries; i++) {
    if (cur + 46 > bytes.length || view.getUint32(cur, true) !== 0x02014b50) {
      throw new Error("Invalid ZIP: bad central directory entry");
    }
    const method = view.getUint16(cur + 10, true);
    const compSize = view.getUint32(cur + 20, true);
    const uncompSize = view.getUint32(cur + 24, true);
    const nameLen = view.getUint16(cur + 28, true);
    const extraLen = view.getUint16(cur + 30, true);
    const commentLen = view.getUint16(cur + 32, true);
    const lfhOff = view.getUint32(cur + 42, true);
    if (cur + 46 + nameLen + extraLen + commentLen > bytes.length) {
      throw new Error("Invalid ZIP: truncated entry name");
    }
    const name = normalizeZipPath(textDecoder.decode(bytes.subarray(cur + 46, cur + 46 + nameLen)));
    cur += 46 + nameLen + extraLen + commentLen;

    if (lfhOff + 30 > bytes.length || view.getUint32(lfhOff, true) !== 0x04034b50) continue;
    const lfNameLen = view.getUint16(lfhOff + 26, true);
    const lfExtraLen = view.getUint16(lfhOff + 28, true);
    const dataStart = lfhOff + 30 + lfNameLen + lfExtraLen;
    if (dataStart + compSize > bytes.length) continue;

    entries.set(name, { name, method, compSize, uncompSize, dataStart });
  }
  return { bytes, entries };
}

export async function readZipBytes(zip: ZipArchive, name: string): Promise<Uint8Array | null> {
  const entry = zip.entries.get(normalizeZipPath(name));
  if (!entry) return null;
  if (entry.uncompSize > MAX_ENTRY_BYTES) {
    throw new Error(`Entry ${name} exceeds ${MAX_ENTRY_BYTES} bytes`);
  }
  const raw = zip.bytes.subarray(entry.dataStart, entry.dataStart + entry.compSize);
  if (entry.method === 0) return raw.slice();
  if (entry.method !== 8) throw new Error(`Unsupported ZIP method ${entry.method}`);

  const ds = new DecompressionStream("deflate-raw");
  const writer = ds.writable.getWriter();
  const copy = new Uint8Array(raw.byteLength);
  copy.set(raw);
  const writePromise = writer.write(copy).then(() => writer.close());
  const out = new Uint8Array(await new Response(ds.readable).arrayBuffer());
  await writePromise;
  return out;
}

export async function readZipText(zip: ZipArchive, name: string): Promise<string | null> {
  const data = await readZipBytes(zip, name);
  return data ? textDecoder.decode(data) : null;
}

function parseXml(xml: string): Document {
  return new DOMParser().parseFromString(xml, "application/xml");
}

function localName(el: Element): string {
  return el.localName || el.tagName.split(":").pop() || el.tagName;
}

function childrenByLocal(parent: Element | Document, name: string): Element[] {
  const out: Element[] = [];
  const children = parent.children;
  for (let i = 0; i < children.length; i++) {
    if (localName(children[i]) === name) out.push(children[i]);
  }
  return out;
}

function firstChildByLocal(parent: Element | Document, name: string): Element | null {
  const children = parent.children;
  for (let i = 0; i < children.length; i++) {
    if (localName(children[i]) === name) return children[i];
  }
  return null;
}

function descendantsByLocal(root: Element | Document, name: string): Element[] {
  return Array.from(root.getElementsByTagNameNS("*", name));
}

function getAttr(el: Element, ...names: string[]): string | null {
  for (const name of names) {
    const direct = el.getAttribute(name);
    if (direct !== null) return direct;
  }
  for (let i = 0; i < el.attributes.length; i++) {
    const a = el.attributes[i];
    if (names.includes(a.localName) || names.includes(a.name)) return a.value;
  }
  return null;
}

async function readRels(zip: ZipArchive, partPath: string): Promise<Map<string, { target: string; type: string }>> {
  const slash = partPath.lastIndexOf("/");
  const relsPath = slash >= 0
    ? `${partPath.slice(0, slash)}/_rels/${partPath.slice(slash + 1)}.rels`
    : `_rels/${partPath}.rels`;
  const xml = await readZipText(zip, relsPath);
  const map = new Map<string, { target: string; type: string }>();
  if (!xml) return map;
  const doc = parseXml(xml);
  for (const rel of descendantsByLocal(doc, "Relationship")) {
    const id = getAttr(rel, "Id");
    const target = getAttr(rel, "Target");
    const type = getAttr(rel, "Type") ?? "";
    if (id && target) {
      map.set(id, {
        target: /^https?:/i.test(target) ? target : resolveRelPath(partPath, target),
        type,
      });
    }
  }
  return map;
}

function mimeFromMediaPath(path: string): string {
  const ext = path.split(".").pop()?.toLowerCase() ?? "";
  if (ext === "png") return "image/png";
  if (ext === "jpg" || ext === "jpeg") return "image/jpeg";
  if (ext === "gif") return "image/gif";
  if (ext === "webp") return "image/webp";
  if (ext === "svg") return "image/svg+xml";
  if (ext === "bmp") return "image/bmp";
  return "application/octet-stream";
}

function resolvePartTargets(
  zip: ZipArchive,
  doc: Document,
  rels: Map<string, { target: string; type: string }>,
  tag: string,
  nameFn: (el: Element) => string,
): { name: string; path: string }[] {
  const out: { name: string; path: string }[] = [];
  for (const el of descendantsByLocal(doc, tag)) {
    const rid = getAttr(el, "id", "r:id");
    const target = rid ? rels.get(rid)?.target : null;
    if (target && zip.entries.has(target)) out.push({ name: nameFn(el), path: target });
  }
  return out;
}

function hexColor(val: string | null | undefined): string | undefined {
  return val && /^[0-9a-fA-F]{6}$/.test(val) ? `#${val}` : undefined;
}

async function loadMediaMap(zip: ZipArchive, prefix: string): Promise<Map<string, string>> {
  const urls = new Map<string, string>();
  for (const name of zip.entries.keys()) {
    if (!name.startsWith(prefix)) continue;
    try {
      const bytes = await readZipBytes(zip, name);
      if (!bytes) continue;
      const blob = new Blob([bytes as BlobPart], { type: mimeFromMediaPath(name) });
      urls.set(name, URL.createObjectURL(blob));
    } catch {
      // Skip unreadable media entries
    }
  }
  return urls;
}

// ---------------------------------------------------------------------------
// XLSX
// ---------------------------------------------------------------------------

export interface XlsxSheet {
  name: string;
  rows: string[][];
  colCount: number;
  totalRows: number;
  truncated: boolean;
}

export function colIndexFromRef(ref: string): number {
  let col = 0;
  for (let i = 0; i < ref.length; i++) {
    const code = ref.charCodeAt(i);
    if (code >= 65 && code <= 90) col = col * 26 + (code - 64);
    else if (code >= 97 && code <= 122) col = col * 26 + (code - 96);
    else break;
  }
  return col > 0 ? col - 1 : -1;
}

export function colLetter(index: number): string {
  let n = index + 1;
  let out = "";
  while (n > 0) {
    const rem = (n - 1) % 26;
    out = String.fromCharCode(65 + rem) + out;
    n = Math.floor((n - 1) / 26);
  }
  return out;
}

export async function parseXlsx(zip: ZipArchive): Promise<XlsxSheet[]> {
  // 1. Shared strings
  const sharedStrings: string[] = [];
  const ssXml = await readZipText(zip, "xl/sharedStrings.xml");
  if (ssXml) {
    const ssDoc = parseXml(ssXml);
    for (const si of descendantsByLocal(ssDoc, "si")) {
      const text = descendantsByLocal(si, "t").map((t) => t.textContent ?? "").join("");
      sharedStrings.push(text);
    }
  }

  // 2. Workbook sheet list & relationships
  const wbRels = await readRels(zip, "xl/workbook.xml");
  const wbXml = await readZipText(zip, "xl/workbook.xml");
  const targets = wbXml
    ? resolvePartTargets(zip, parseXml(wbXml), wbRels, "sheet", (sh) => getAttr(sh, "name") ?? "Sheet")
    : [];
  if (!targets.length) {
    const fallback = [...zip.entries.keys()]
      .filter((k) => k.startsWith("xl/worksheets/") && k.endsWith(".xml"))
      .sort();
    fallback.forEach((p, i) => targets.push({ name: `Sheet ${i + 1}`, path: p }));
  }

  const sheets: XlsxSheet[] = [];
  for (const { name, path } of targets) {
    const xml = await readZipText(zip, path);
    if (!xml) continue;
    const doc = parseXml(xml);
    const rowEls = descendantsByLocal(doc, "row");
    const totalRows = rowEls.length;
    const rows: string[][] = [];
    let colCount = 0;
    let truncated = totalRows > MAX_XLSX_ROWS;

    for (let ri = 0; ri < Math.min(rowEls.length, MAX_XLSX_ROWS); ri++) {
      const rEl = rowEls[ri];
      const cells = childrenByLocal(rEl, "c");
      const row: string[] = [];
      let nextCol = 0;
      for (const c of cells) {
        const ref = getAttr(c, "r") ?? "";
        const colIdx = ref ? colIndexFromRef(ref) : nextCol;
        const idx = colIdx >= 0 ? colIdx : nextCol;
        nextCol = idx + 1;
        if (idx >= MAX_XLSX_COLS) {
          truncated = true;
          continue;
        }
        while (row.length < idx) row.push("");
        const type = getAttr(c, "t") ?? "n";
        let val = "";
        if (type === "s") {
          const v = firstChildByLocal(c, "v")?.textContent ?? "";
          const si = parseInt(v, 10);
          val = Number.isFinite(si) ? (sharedStrings[si] ?? "") : v;
        } else if (type === "inlineStr") {
          val = descendantsByLocal(c, "t").map((t) => t.textContent ?? "").join("");
        } else if (type === "b") {
          const v = firstChildByLocal(c, "v")?.textContent ?? "";
          val = v === "1" ? "TRUE" : "FALSE";
        } else {
          val = firstChildByLocal(c, "v")?.textContent ?? "";
        }
        row[idx] = val;
        if (idx + 1 > colCount) colCount = idx + 1;
      }
      rows.push(row);
    }
    sheets.push({ name, rows, colCount, totalRows, truncated });
  }
  return sheets;
}

// ---------------------------------------------------------------------------
// DOCX
// ---------------------------------------------------------------------------

export interface DocxRun {
  text: string;
  bold?: boolean;
  italic?: boolean;
  underline?: boolean;
  strike?: boolean;
  color?: string;
  href?: string;
}

export type DocxBlock =
  | { type: "heading"; level: number; runs: DocxRun[] }
  | { type: "paragraph"; runs: DocxRun[] }
  | { type: "list-item"; ordered: boolean; runs: DocxRun[] }
  | { type: "table"; rows: DocxBlock[][][] }
  | { type: "image"; src: string; alt: string };

export interface DocxDocument {
  blocks: DocxBlock[];
  mediaUrls: string[];
}

function parseDocxRuns(
  container: Element,
  rels: Map<string, { target: string; type: string }>,
  href?: string,
): DocxRun[] {
  const runs: DocxRun[] = [];
  for (const ch of container.children) {
    const tag = localName(ch);
    if (tag === "hyperlink") {
      const rid = getAttr(ch, "id", "r:id");
      const target = rid ? rels.get(rid)?.target : undefined;
      const safeHref = target && /^https?:/i.test(target) ? target : undefined;
      runs.push(...parseDocxRuns(ch, rels, safeHref));
    } else if (tag === "r") {
      const rPr = firstChildByLocal(ch, "rPr");
      const bold = !!(rPr && firstChildByLocal(rPr, "b"));
      const italic = !!(rPr && firstChildByLocal(rPr, "i"));
      const underline = !!(rPr && firstChildByLocal(rPr, "u"));
      const strike = !!(rPr && firstChildByLocal(rPr, "strike"));
      const color = hexColor(rPr ? getAttr(firstChildByLocal(rPr, "color") ?? rPr, "val") : null);
      let text = "";
      for (const node of ch.children) {
        const nt = localName(node);
        if (nt === "t") text += node.textContent ?? "";
        else if (nt === "tab") text += "\t";
        else if (nt === "br") text += "\n";
      }
      if (text) runs.push({ text, bold, italic, underline, strike, color, href });
    }
  }
  return runs;
}

function extractParagraphImages(
  p: Element,
  rels: Map<string, { target: string; type: string }>,
  media: Map<string, string>,
): DocxBlock[] {
  const images: DocxBlock[] = [];
  for (const blip of descendantsByLocal(p, "blip")) {
    const rid = getAttr(blip, "embed", "r:embed");
    const target = rid ? rels.get(rid)?.target : null;
    const src = target ? media.get(target) : null;
    if (src) images.push({ type: "image", src, alt: target?.split("/").pop() ?? "image" });
  }
  return images;
}

export async function parseDocx(zip: ZipArchive): Promise<DocxDocument> {
  const xml = await readZipText(zip, "word/document.xml");
  if (!xml) throw new Error("Missing word/document.xml");
  const rels = await readRels(zip, "word/document.xml");
  const media = await loadMediaMap(zip, "word/media/");

  // Light numbering lookup to distinguish ordered vs bullet lists
  const numOrdered = new Map<string, boolean>();
  const numXml = await readZipText(zip, "word/numbering.xml");
  if (numXml) {
    const nd = parseXml(numXml);
    const absOrdered = new Map<string, boolean>();
    for (const abs of descendantsByLocal(nd, "abstractNum")) {
      const id = getAttr(abs, "abstractNumId");
      const fmt = descendantsByLocal(abs, "numFmt")[0];
      const val = fmt ? getAttr(fmt, "val") : null;
      if (id) absOrdered.set(id, val === "decimal" || val === "lowerLetter" || val === "upperRoman");
    }
    for (const num of descendantsByLocal(nd, "num")) {
      const id = getAttr(num, "numId");
      const absRef = firstChildByLocal(num, "abstractNumId");
      const absId = absRef ? getAttr(absRef, "val") : null;
      if (id && absId) numOrdered.set(id, absOrdered.get(absId) ?? false);
    }
  }

  const doc = parseXml(xml);
  const body = descendantsByLocal(doc, "body")[0] ?? doc.documentElement;
  const blocks: DocxBlock[] = [];

  const parseContainer = (el: Element): DocxBlock[] => {
    const out: DocxBlock[] = [];
    for (const ch of el.children) {
      const tag = localName(ch);
      if (tag === "p") {
        const pPr = firstChildByLocal(ch, "pPr");
        const pStyle = pPr ? getAttr(firstChildByLocal(pPr, "pStyle") ?? pPr, "val") : null;
        const numPr = pPr ? firstChildByLocal(pPr, "numPr") : null;
        const runs = parseDocxRuns(ch, rels);
        const imgs = extractParagraphImages(ch, rels, media);

        const headingMatch = pStyle ? /^(?:Heading|heading)(\d)$/.exec(pStyle) : null;
        if (pStyle === "Title") {
          if (runs.length) out.push({ type: "heading", level: 1, runs });
        } else if (pStyle === "Subtitle") {
          if (runs.length) out.push({ type: "heading", level: 2, runs });
        } else if (headingMatch) {
          const level = Math.min(4, Math.max(1, parseInt(headingMatch[1], 10)));
          if (runs.length) out.push({ type: "heading", level, runs });
        } else if (numPr) {
          const numIdEl = firstChildByLocal(numPr, "numId");
          const numId = numIdEl ? getAttr(numIdEl, "val") : null;
          out.push({ type: "list-item", ordered: !!(numId && numOrdered.get(numId)), runs });
        } else if (runs.length) {
          out.push({ type: "paragraph", runs });
        }
        out.push(...imgs);
      } else if (tag === "tbl") {
        const rows: DocxBlock[][][] = [];
        for (const tr of childrenByLocal(ch, "tr")) {
          const cells: DocxBlock[][] = [];
          for (const tc of childrenByLocal(tr, "tc")) {
            cells.push(parseContainer(tc));
          }
          if (cells.length) rows.push(cells);
        }
        if (rows.length) out.push({ type: "table", rows });
      }
    }
    return out;
  };

  blocks.push(...parseContainer(body));
  return { blocks, mediaUrls: [...media.values()] };
}

// ---------------------------------------------------------------------------
// PPTX
// ---------------------------------------------------------------------------

export interface PptxParagraph {
  text: string;
  align?: string;
  bullet?: boolean;
  fontSizePt?: number;
  bold?: boolean;
  italic?: boolean;
  color?: string;
}

export type PptxElement =
  | { type: "text"; x: number; y: number; w: number; h: number; paragraphs: PptxParagraph[] }
  | { type: "image"; x: number; y: number; w: number; h: number; src: string; alt: string };

export interface PptxSlide {
  index: number;
  background?: string;
  elements: PptxElement[];
  notes: string;
}

export interface PptxDeck {
  width: number;
  height: number;
  slides: PptxSlide[];
  mediaUrls: string[];
}

function readXfrm(sp: Element): { x: number; y: number; w: number; h: number } | null {
  const xfrm = descendantsByLocal(sp, "xfrm")[0];
  if (!xfrm) return null;
  const off = firstChildByLocal(xfrm, "off");
  const ext = firstChildByLocal(xfrm, "ext");
  if (!off || !ext) return null;
  const x = Number(getAttr(off, "x") ?? NaN);
  const y = Number(getAttr(off, "y") ?? NaN);
  const w = Number(getAttr(ext, "cx") ?? NaN);
  const h = Number(getAttr(ext, "cy") ?? NaN);
  if (![x, y, w, h].every(Number.isFinite) || w <= 0 || h <= 0) return null;
  return { x, y, w, h };
}

function readSrgbColor(parent: Element | null | undefined): string | undefined {
  if (!parent) return undefined;
  const srgb = descendantsByLocal(parent, "srgbClr")[0];
  return hexColor(srgb ? getAttr(srgb, "val") : null);
}

export async function parsePptx(zip: ZipArchive): Promise<PptxDeck> {
  const media = await loadMediaMap(zip, "ppt/media/");
  let width = 9144000; // default 10 in (4:3) or overridden by sldSz
  let height = 5143500;

  const presRels = await readRels(zip, "ppt/presentation.xml");
  const presXml = await readZipText(zip, "ppt/presentation.xml");
  const slidePaths: string[] = [];
  if (presXml) {
    const presDoc = parseXml(presXml);
    const sz = descendantsByLocal(presDoc, "sldSz")[0];
    if (sz) {
      const cx = Number(getAttr(sz, "cx") ?? NaN);
      const cy = Number(getAttr(sz, "cy") ?? NaN);
      if (Number.isFinite(cx) && cx > 0 && Number.isFinite(cy) && cy > 0) {
        width = cx;
        height = cy;
      }
    }
    slidePaths.push(...resolvePartTargets(zip, presDoc, presRels, "sldId", () => "").map((t) => t.path));
  }
  if (!slidePaths.length) {
    slidePaths.push(
      ...[...zip.entries.keys()]
        .filter((k) => /^ppt\/slides\/slide\d+\.xml$/.test(k))
        .sort((a, b) => {
          const na = parseInt(a.match(/\d+/)?.[0] ?? "0", 10);
          const nb = parseInt(b.match(/\d+/)?.[0] ?? "0", 10);
          return na - nb;
        }),
    );
  }

  const slides: PptxSlide[] = [];
  for (let i = 0; i < slidePaths.length; i++) {
    const path = slidePaths[i];
    const xml = await readZipText(zip, path);
    if (!xml) continue;
    const rels = await readRels(zip, path);
    const doc = parseXml(xml);
    const bgEl = descendantsByLocal(doc, "bg")[0];
    const background = readSrgbColor(bgEl);
    const elements: PptxElement[] = [];

    const collect = (container: Element) => {
      for (const ch of container.children) {
        const tag = localName(ch);
        if (tag === "grpSp") {
          collect(ch);
        } else if (tag === "pic") {
          const box = readXfrm(ch);
          const blip = descendantsByLocal(ch, "blip")[0];
          const rid = blip ? getAttr(blip, "embed", "r:embed") : null;
          const target = rid ? rels.get(rid)?.target : null;
          const src = target ? media.get(target) : null;
          if (box && src) {
            elements.push({ type: "image", ...box, src, alt: target?.split("/").pop() ?? "image" });
          }
        } else if (tag === "sp") {
          const txBody = firstChildByLocal(ch, "txBody");
          if (!txBody) continue;
          const paragraphs: PptxParagraph[] = [];
          for (const p of childrenByLocal(txBody, "p")) {
            const pPr = firstChildByLocal(p, "pPr");
            const algn = pPr ? getAttr(pPr, "algn") : null;
            const bullet = !!(pPr && (firstChildByLocal(pPr, "buChar") || firstChildByLocal(pPr, "buAutoNum")));
            const runs = childrenByLocal(p, "r");
            const text = runs.map((r) => firstChildByLocal(r, "t")?.textContent ?? "").join("");
            if (!text.trim()) continue;
            const firstRPr = runs[0] ? firstChildByLocal(runs[0], "rPr") : null;
            const szRaw = firstRPr ? getAttr(firstRPr, "sz") : null;
            const fontSizePt = szRaw ? Number(szRaw) / 100 : undefined;
            const bold = !!(firstRPr && getAttr(firstRPr, "b") === "1");
            const italic = !!(firstRPr && getAttr(firstRPr, "i") === "1");
            const color = readSrgbColor(firstRPr);
            paragraphs.push({
              text,
              align: algn === "ctr" ? "center" : algn === "r" ? "right" : "left",
              bullet,
              fontSizePt,
              bold,
              italic,
              color,
            });
          }
          if (!paragraphs.length) continue;
          const box = readXfrm(ch) ?? {
            x: width * 0.06,
            y: height * (0.08 + elements.length * 0.14),
            w: width * 0.88,
            h: height * 0.16,
          };
          elements.push({ type: "text", ...box, paragraphs });
        }
      }
    };

    const spTree = descendantsByLocal(doc, "spTree")[0];
    if (spTree) collect(spTree);

    // Optional speaker notes
    let notes = "";
    for (const rel of rels.values()) {
      if (rel.type.includes("notesSlide") && zip.entries.has(rel.target)) {
        const nXml = await readZipText(zip, rel.target);
        if (nXml) {
          const nDoc = parseXml(nXml);
          notes = descendantsByLocal(nDoc, "t").map((t) => t.textContent ?? "").join(" ").trim();
        }
        break;
      }
    }

    slides.push({ index: i + 1, background, elements, notes });
  }

  return { width, height, slides, mediaUrls: [...media.values()] };
}
