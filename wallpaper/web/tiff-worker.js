// Decodes parts of TIFF files off the main thread. A render reads only the blocks (tiles or
// strips) that cover the asked region, from the smallest overview that is sharp enough, a band
// at a time, and posts each band as soon as it is decoded.

import "./vendor/geotiff/geotiff.js"; // a UMD bundle: it defines globalThis.GeoTIFF

const BAND_PIXELS = 2e6;
const KEEP_OPEN = 8;
const files = new Map(); // key -> Promise of an opened file, oldest first
const cancelled = new Set();

async function open(file) {
  const tiff = await globalThis.GeoTIFF.fromBlob(file);
  const first = await tiff.getImage(0);
  const levels = [first];
  const ratio = first.getWidth() / first.getHeight();
  const count = await tiff.getImageCount();
  // Reduced copies of the first page. Other pages and transparency masks are not overviews.
  for (let i = 1; i < count; i++) {
    const image = await tiff.getImage(i);
    const type = image.fileDirectory.getValue("NewSubfileType") || 0;
    const previous = levels[levels.length - 1].getWidth();
    const smaller = image.getWidth() < previous && Math.abs(image.getWidth() / image.getHeight() / ratio - 1) < 0.02;
    if (!(type & 4) && smaller && (type & 1 || Math.abs(previous / image.getWidth() - 2) < 0.1)) levels.push(image);
  }
  return { levels, width: first.getWidth(), height: first.getHeight(), range: null };
}

function opened(key, file) {
  let entry = files.get(key);
  if (!entry) {
    entry = open(file);
    entry.catch(() => files.delete(key));
    files.set(key, entry);
    if (files.size > KEEP_OPEN) files.delete(files.keys().next().value);
  }
  return entry;
}

/** The window of `image` as RGBA bytes. */
async function readRGBA(doc, image, window) {
  const w = window[2] - window[0];
  const h = window[3] - window[1];
  const format = image.getSampleFormat() || 1;
  let data;
  let map = (v) => v;
  if (format === 1) {
    data = await image.readRGB({ window, interleave: true, enableAlpha: true });
    const bits = image.getBitsPerSample(0);
    // RGB samples come back as stored; the other colour models are already 8 bit.
    if (image.fileDirectory.getValue("PhotometricInterpretation") === 2 && bits > 8) map = (v) => v / 2 ** (bits - 8);
  } else {
    // Signed and floating point data (scientific and map images): stretch to the range seen first.
    const samples = image.getSamplesPerPixel() >= 3 ? [0, 1, 2] : [0];
    data = await image.readRasters({ window, interleave: true, samples });
    if (!doc.range) {
      let lo = Infinity;
      let hi = -Infinity;
      for (const v of data) {
        if (Number.isFinite(v) && v > -1e30) {
          lo = Math.min(lo, v);
          hi = Math.max(hi, v);
        }
      }
      doc.range = [lo, hi > lo ? hi : lo + 1];
    }
    const [lo, hi] = doc.range;
    map = (v) => ((v - lo) * 255) / (hi - lo);
  }
  const channels = data.length / (w * h);
  const rgba = new Uint8ClampedArray(w * h * 4);
  for (let i = 0, j = 0; j < rgba.length; i += channels, j += 4) {
    rgba[j] = map(data[i]);
    rgba[j + 1] = map(data[channels >= 3 ? i + 1 : i]);
    rgba[j + 2] = map(data[channels >= 3 ? i + 2 : i]);
    rgba[j + 3] = channels === 4 ? map(data[i + 3]) : 255;
  }
  return new ImageData(rgba, w, h);
}

/** Renders the region `rect` (full-resolution pixels) at dw x dh. */
async function render({ id, key, file, rect, dw, dh }) {
  const doc = await opened(key, file);
  const wanted = (dw / rect.w) * doc.width; // the level width that is sharp enough
  const image = [...doc.levels].reverse().find((level) => level.getWidth() >= wanted * 0.99) || doc.levels[0];
  const fx = image.getWidth() / doc.width;
  const fy = image.getHeight() / doc.height;
  const x = rect.x * fx;
  const y = rect.y * fy;
  const kx = dw / (rect.w * fx);
  const ky = dh / (rect.h * fy);
  const x0 = Math.max(0, Math.floor(x));
  const x1 = Math.min(image.getWidth(), Math.ceil(x + rect.w * fx));
  const y0 = Math.max(0, Math.floor(y));
  const y1 = Math.min(image.getHeight(), Math.ceil(y + rect.h * fy));
  // Whole blocks per band, so that no block is decoded twice. A file stored as one huge strip
  // has only one band.
  const block = Math.min(image.getTileHeight(), image.getHeight());
  const rows = Math.max(1, Math.floor(Math.min(BAND_PIXELS / (x1 - x0), (y1 - y0) / 12) / block)) * block;
  for (let top = y0; top < y1; ) {
    if (cancelled.has(id)) return;
    const bottom = Math.min(y1, Math.floor(top / block) * block + rows);
    const pixels = await readRGBA(doc, image, [x0, top, x1, bottom]);
    if (cancelled.has(id)) return;
    const source = new OffscreenCanvas(pixels.width, pixels.height);
    source.getContext("2d").putImageData(pixels, 0, 0);
    const at = Math.round((top - y) * ky);
    const height = Math.round((bottom - y) * ky) - at;
    if (height > 0) {
      const band = new OffscreenCanvas(dw, height);
      const ctx = band.getContext("2d");
      ctx.imageSmoothingQuality = "high";
      ctx.drawImage(source, (x0 - x) * kx, 0, (x1 - x0) * kx, height);
      const bitmap = band.transferToImageBitmap();
      self.postMessage({ id, bitmap, y: at }, [bitmap]);
    }
    top = bottom;
  }
}

function message(err) {
  const text = String(err?.message || err);
  if (/compression method identifier: [234]\b/i.test(text)) return "this TIFF uses fax (CCITT) compression, which is not supported";
  return text;
}

self.onmessage = async ({ data }) => {
  const { id, type } = data;
  if (type === "cancel") {
    cancelled.add(id);
    return;
  }
  try {
    if (type === "info") {
      const doc = await opened(data.key, data.file);
      self.postMessage({ id, done: true, value: { width: doc.width, height: doc.height, levels: doc.levels.length } });
    } else {
      await render(data);
      self.postMessage({ id, done: true });
    }
  } catch (err) {
    self.postMessage({ id, done: true, error: message(err) });
  }
  cancelled.delete(id);
};
