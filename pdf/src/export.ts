// @ts-expect-error served from the vendored pdf.js, not bundled
import { AnnotationMode, ImageKind, OPS } from "/build/pdf.mjs";
import { app } from "./pdfjs";

export function parsePages(input: string, count: number) {
  const pages = new Set<number>();
  for (const part of input.split(",")) {
    const match = /^(\d+)(?:\s*-\s*(\d+))?$/.exec(part.trim());
    const first = Number(match?.[1]);
    const last = Number(match?.[2] ?? match?.[1]);
    if (!match || first < 1 || last < first || last > count) {
      throw new Error(`Enter pages from 1 to ${count}, such as 1, 3-5.`);
    }
    for (let page = first; page <= last; page++) pages.add(page);
  }
  return [...pages].sort((a, b) => a - b);
}

export async function exportPages(pdf: any, pages: number[]) {
  app.pdfViewer?._layerProperties?.annotationEditorUIManager?.endCurrentEditing();
  const { pageInfos, copyLevels } = pdf.pagesMapper.extractPages(pages);
  const bytes = await pdf.extractPages(pageInfos, copyLevels);
  if (!bytes?.length) throw new Error("pdf.js could not extract the selected pages.");
  return new Blob([bytes], { type: "application/pdf" });
}

export function releaseUrl(url: string) {
  // A file manager may request the URL after the drag has ended and the panel has closed.
  window.setTimeout(() => URL.revokeObjectURL(url), 60_000);
}

export function download(blob: Blob, filename: string) {
  const url = URL.createObjectURL(blob);
  const link = document.createElement("a");
  link.href = url;
  link.download = filename;
  link.click();
  releaseUrl(url);
}

export function dragFile(e: DragEvent, blob: Blob, filename: string, url: string) {
  const transfer = e.dataTransfer;
  if (!transfer) return;
  transfer.effectAllowed = "copy";
  transfer.items.add(new File([blob], filename, { type: blob.type }));
  transfer.setData("DownloadURL", `${blob.type}:${filename.replaceAll(":", "_")}:${url}`);
}

interface ImageDataSource {
  width: number;
  height: number;
  bitmap?: ImageBitmap;
  kind?: number;
  data?: Uint8Array;
}

type Crop = { x: number; y: number; w: number; h: number };

function imageCanvas(image: ImageDataSource) {
  const { width, height, bitmap, kind, data } = image;
  const canvas = document.createElement("canvas");
  canvas.width = width;
  canvas.height = height;
  const ctx = canvas.getContext("2d")!;
  if (bitmap) {
    ctx.drawImage(bitmap, 0, 0);
  } else {
    if (!data || ![ImageKind.RGBA_32BPP, ImageKind.RGB_24BPP, ImageKind.GRAYSCALE_1BPP].includes(kind)) {
      throw new Error("Unsupported embedded image format.");
    }
    const pixels = ctx.createImageData(width, height);
    if (kind === ImageKind.RGBA_32BPP) {
      pixels.data.set(data);
    } else {
      for (let y = 0; y < height; y++) {
        for (let x = 0; x < width; x++) {
          const i = y * width + x;
          if (kind === ImageKind.RGB_24BPP) {
            pixels.data[i * 4] = data[i * 3];
            pixels.data[i * 4 + 1] = data[i * 3 + 1];
            pixels.data[i * 4 + 2] = data[i * 3 + 2];
          } else {
            const gray = data[y * Math.ceil(width / 8) + (x >> 3)] & (128 >> (x & 7)) ? 255 : 0;
            pixels.data.fill(gray, i * 4, i * 4 + 3);
          }
          pixels.data[i * 4 + 3] = 255;
        }
      }
    }
    ctx.putImageData(pixels, 0, 0);
  }
  return canvas;
}

async function encodePng(canvas: HTMLCanvasElement, crop?: Crop) {
  if (crop) {
    const cropped = document.createElement("canvas");
    cropped.width = crop.w;
    cropped.height = crop.h;
    cropped.getContext("2d")!.drawImage(canvas, crop.x, crop.y, crop.w, crop.h, 0, 0, crop.w, crop.h);
    canvas = cropped;
  }
  try {
    return await new Promise<Blob>((resolve, reject) => canvas.toBlob((blob) => {
      if (blob) resolve(blob);
      else reject(new Error("Could not encode the image as PNG."));
    }, "image/png"));
  } finally {
    canvas.width = canvas.height = 0;
  }
}

export async function pageImage(pdf: any, number: number, signal: AbortSignal) {
  const page = await pdf.getPage(number);
  signal.throwIfAborted();
  const original = page.getViewport({ scale: 1 });
  const viewport = page.getViewport({
    scale: Math.min(2, 2048 / Math.max(original.width, original.height)),
  });
  const canvas = document.createElement("canvas");
  canvas.width = Math.max(1, Math.ceil(viewport.width));
  canvas.height = Math.max(1, Math.ceil(viewport.height));
  const task = page.render({ canvas, viewport, annotationMode: AnnotationMode.ENABLE_STORAGE });
  const cancel = () => task.cancel();
  signal.addEventListener("abort", cancel, { once: true });
  try {
    await task.promise;
    const { width, height } = canvas;
    return { blob: await encodePng(canvas), width, height };
  } finally {
    signal.removeEventListener("abort", cancel);
    canvas.width = canvas.height = 0;
  }
}

export async function pageImages(pdf: any, number: number, signal: AbortSignal) {
  const page = await pdf.getPage(number);
  const { fnArray, argsArray } = await page.getOperatorList({ annotationMode: AnnotationMode.DISABLE });
  const seen = new Set<string>();
  const images: { blob: Blob; width: number; height: number }[] = [];
  for (const [index, op] of fnArray.entries()) {
    signal.throwIfAborted();
    const args = argsArray[index];
    let source: ImageDataSource;
    if (op === OPS.paintImageXObject || op === OPS.paintImageXObjectRepeat) {
      const id = args[0];
      if (seen.has(id)) continue;
      seen.add(id);
      const objects = id.startsWith("g_") ? page.commonObjs : page.objs;
      source = await new Promise((resolve, reject) => objects.get(id, resolve, reject));
    } else if (op === OPS.paintInlineImageXObject || op === OPS.paintInlineImageXObjectGroup) {
      source = args[0];
    }
    signal.throwIfAborted();
    if (!source) continue;
    const canvas = imageCanvas(source);
    if (op === OPS.paintInlineImageXObjectGroup) {
      try {
        for (const crop of args[1] as Crop[]) {
          signal.throwIfAborted();
          images.push({ blob: await encodePng(canvas, crop), width: crop.w, height: crop.h });
        }
      } finally {
        canvas.width = canvas.height = 0;
      }
    } else {
      images.push({ blob: await encodePng(canvas), width: source.width, height: source.height });
    }
  }
  return images;
}
