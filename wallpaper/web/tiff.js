// TIFF support for the page: Chromium cannot decode TIFF, so a worker does (tiff-worker.js).
// decodeBitmap() is what the rest of the app uses to decode any image.

import { extensionOf } from "./imageinfo.js";

export const isTiff = (name) => ["tif", "tiff"].includes(extensionOf(name));

const workers = {};
const pending = new Map(); // request id -> { onMessage }
const keys = new WeakMap(); // item -> key under which the worker keeps the file open
let serial = 0;

/** "view" is for what is on screen now, so that thumbnails never make it wait. */
function worker(name) {
  if (!workers[name]) {
    workers[name] = new Worker("/tiff-worker.js", { type: "module" });
    workers[name].onmessage = ({ data }) => pending.get(data.id)?.(data);
    workers[name].onerror = (e) => console.error("md-wallpaper: TIFF worker failed", e.message);
  }
  return workers[name];
}

async function request(name, type, item, params, { onBand, signal } = {}) {
  const file = await item.getFile();
  if (signal?.aborted) throw new DOMException("cancelled", "AbortError");
  if (!keys.has(item)) keys.set(item, ++serial);
  const id = ++serial;
  const target = worker(name);
  return new Promise((resolve, reject) => {
    const abort = () => {
      target.postMessage({ id, type: "cancel" });
      pending.delete(id);
      reject(new DOMException("cancelled", "AbortError"));
    };
    signal?.addEventListener("abort", abort, { once: true });
    pending.set(id, (data) => {
      if (data.bitmap) {
        onBand?.(data.bitmap, data.y);
        data.bitmap.close();
      }
      if (!data.done) return;
      pending.delete(id);
      signal?.removeEventListener("abort", abort);
      if (data.error) reject(new Error(data.error));
      else resolve(data.value);
    });
    target.postMessage({ id, type, key: keys.get(item), file, ...params });
  });
}

/** { width, height, levels }, read from the file's directories only. */
export const tiffInfo = (item, name = "view") => request(name, "info", item, {});

/** Draws the region `rect` (image pixels) over the whole of `canvas`, band by band. */
export function tiffDraw(item, rect, canvas, { signal, name = "view" } = {}) {
  const ctx = canvas.getContext("2d");
  return request(name, "render", item, { rect, dw: canvas.width, dh: canvas.height }, {
    signal,
    onBand: (bitmap, y) => ctx.drawImage(bitmap, 0, y),
  });
}

/**
 * Any image as { bitmap, width, height }, the latter being the image's own size. A TIFF larger
 * than maxSide is decoded reduced to it.
 */
export async function decodeBitmap(item, { maxSide = 4096, resizeWidth } = {}) {
  if (isTiff(item.name)) {
    const { width, height } = await tiffInfo(item, "background");
    const k = Math.min(1, maxSide / Math.max(width, height));
    const canvas = new OffscreenCanvas(Math.max(1, Math.round(width * k)), Math.max(1, Math.round(height * k)));
    await tiffDraw(item, { x: 0, y: 0, w: width, h: height }, canvas, { name: "background" });
    return { bitmap: canvas.transferToImageBitmap(), width, height };
  }
  const options = { imageOrientation: "from-image" };
  if (resizeWidth) Object.assign(options, { resizeWidth, resizeQuality: "medium" });
  const bitmap = await createImageBitmap(await item.getFile(), options);
  return { bitmap, width: bitmap.width, height: bitmap.height };
}
