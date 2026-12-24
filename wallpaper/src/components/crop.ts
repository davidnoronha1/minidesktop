// Cropping the framed part of an image to the size of this screen.

import { writeFile } from "@aerogel/ui/storage";
import { screenResolution } from "/screen.js";
import { decodeBitmap, isTiff, tiffDraw } from "/tiff.js";

/** In image pixels. */
export interface Region {
  x: number;
  y: number;
  w: number;
  h: number;
}

/** Asks where to save, and resolves with the handle of the new PNG. */
export async function saveCrop(item: any, region: Region): Promise<FileSystemFileHandle> {
  const { w, h } = screenResolution();
  const handle = await (window as any).showSaveFilePicker({
    suggestedName: `${item.name.replace(/\.[^.]*$/, "")}-crop-${w}x${h}.png`,
    startIn: "pictures",
    types: [{ description: "PNG image", accept: { "image/png": [".png"] } }],
  });
  const canvas = new OffscreenCanvas(w, h);
  if (isTiff(item.name)) {
    await tiffDraw(item, region, canvas);
  } else {
    const { bitmap } = await decodeBitmap(item);
    const ctx = canvas.getContext("2d")!;
    ctx.imageSmoothingQuality = "high";
    ctx.drawImage(bitmap, region.x, region.y, region.w, region.h, 0, 0, w, h);
    bitmap.close();
  }
  await writeFile(handle, await canvas.convertToBlob({ type: "image/png" }));
  return handle;
}

export function cropLabel({ w, h }: Region) {
  const upscale = screenResolution().w / w;
  return `keeps ${Math.round(w)}×${Math.round(h)} px${upscale > 1.01 ? `, ${upscale.toFixed(1)}× upscale` : ""}`;
}
