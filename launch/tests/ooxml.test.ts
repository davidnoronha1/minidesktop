import { expect, test } from "bun:test";
import { deflateRawSync } from "node:zlib";
import {
  colIndexFromRef,
  colLetter,
  normalizeZipPath,
  parseZip,
  readZipText,
  resolveRelPath,
} from "../../ui/launch/preview/ooxml";

function buildZip(files: { name: string; data: string; deflate?: boolean }[]): Uint8Array {
  const enc = new TextEncoder();
  const chunks: number[] = [];
  const cdChunks: number[] = [];
  const pushU16 = (arr: number[], v: number) => arr.push(v & 0xff, (v >> 8) & 0xff);
  const pushU32 = (arr: number[], v: number) =>
    arr.push(v & 0xff, (v >> 8) & 0xff, (v >> 16) & 0xff, (v >> 24) & 0xff);

  for (const f of files) {
    const nameBytes = enc.encode(f.name);
    const raw = enc.encode(f.data);
    const body = f.deflate ? new Uint8Array(deflateRawSync(raw)) : raw;
    const method = f.deflate ? 8 : 0;
    const offset = chunks.length;

    // Local file header
    pushU32(chunks, 0x04034b50);
    pushU16(chunks, 20);
    pushU16(chunks, 0);
    pushU16(chunks, method);
    pushU16(chunks, 0);
    pushU16(chunks, 0);
    pushU32(chunks, 0);
    pushU32(chunks, body.length);
    pushU32(chunks, raw.length);
    pushU16(chunks, nameBytes.length);
    pushU16(chunks, 0);
    chunks.push(...nameBytes, ...body);

    // Central directory header
    pushU32(cdChunks, 0x02014b50);
    pushU16(cdChunks, 20);
    pushU16(cdChunks, 20);
    pushU16(cdChunks, 0);
    pushU16(cdChunks, method);
    pushU16(cdChunks, 0);
    pushU16(cdChunks, 0);
    pushU32(cdChunks, 0);
    pushU32(cdChunks, body.length);
    pushU32(cdChunks, raw.length);
    pushU16(cdChunks, nameBytes.length);
    pushU16(cdChunks, 0);
    pushU16(cdChunks, 0);
    pushU16(cdChunks, 0);
    pushU16(cdChunks, 0);
    pushU32(cdChunks, 0);
    pushU32(cdChunks, offset);
    cdChunks.push(...nameBytes);
  }

  const cdOff = chunks.length;
  chunks.push(...cdChunks);
  pushU32(chunks, 0x06054b50);
  pushU16(chunks, 0);
  pushU16(chunks, 0);
  pushU16(chunks, files.length);
  pushU16(chunks, files.length);
  pushU32(chunks, cdChunks.length);
  pushU32(chunks, cdOff);
  pushU16(chunks, 0);
  return new Uint8Array(chunks);
}

test("ooxml path normalization and column helpers", () => {
  expect(normalizeZipPath("./xl//worksheets/../workbook.xml")).toBe("xl/workbook.xml");
  expect(resolveRelPath("xl/workbook.xml", "worksheets/sheet1.xml")).toBe("xl/worksheets/sheet1.xml");
  expect(resolveRelPath("ppt/slides/slide1.xml", "../media/image1.png")).toBe("ppt/media/image1.png");
  expect(resolveRelPath("word/document.xml", "/word/media/pic.png")).toBe("word/media/pic.png");

  expect(colIndexFromRef("A1")).toBe(0);
  expect(colIndexFromRef("Z12")).toBe(25);
  expect(colIndexFromRef("AA5")).toBe(26);
  expect(colIndexFromRef("AZ3")).toBe(51);
  expect(colLetter(0)).toBe("A");
  expect(colLetter(25)).toBe("Z");
  expect(colLetter(26)).toBe("AA");
  expect(colLetter(51)).toBe("AZ");
});

test("parseZip and readZipText support stored and deflate-raw entries", async () => {
  const bytes = buildZip([
    { name: "stored.txt", data: "hello stored", deflate: false },
    { name: "xl/sharedStrings.xml", data: "<sst><si><t>Revenue 2026</t></si></sst>", deflate: true },
  ]);
  const zip = parseZip(bytes);
  expect(zip.entries.size).toBe(2);
  expect(await readZipText(zip, "stored.txt")).toBe("hello stored");
  expect(await readZipText(zip, "xl/sharedStrings.xml")).toBe("<sst><si><t>Revenue 2026</t></si></sst>");
  expect(await readZipText(zip, "missing.xml")).toBeNull();
});
