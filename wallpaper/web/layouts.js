// The ways to lay a wallpaper out on a screen, and drawing one.

export const MODES = [
  { id: "fill", label: "Fill", desc: "crop to cover" },
  { id: "fit", label: "Fit", desc: "show it all, with borders" },
  { id: "stretch", label: "Stretch", desc: "ignore the aspect ratio" },
  { id: "center", label: "Center", desc: "no scaling" },
  { id: "tile", label: "Tile", desc: "repeat from the top left" },
  { id: "solid_color", label: "Solid colour", desc: "background only" },
];

/** Where a w×h image goes on a W×H screen: { x, y, w, h }, the first tile for "tile". */
export function placement(mode, w, h, W, H) {
  if (mode === "stretch") return { x: 0, y: 0, w: W, h: H };
  if (mode === "tile") return { x: 0, y: 0, w, h };
  const scale = mode === "fill" ? Math.max(W / w, H / h) : mode === "fit" ? Math.min(W / w, H / h) : 1;
  return { x: (W - w * scale) / 2, y: (H - h * scale) / 2, w: w * scale, h: h * scale };
}

/**
 * Draws a screen of output.w×output.h, scaled to the canvas. `image` is { bitmap, width, height };
 * the size is the image's own, as the bitmap may be a reduced decode of it.
 */
export function drawLayout(canvas, mode, image, output, color) {
  const ctx = canvas.getContext("2d");
  const sx = canvas.width / output.w;
  const sy = canvas.height / output.h;
  ctx.fillStyle = color;
  ctx.fillRect(0, 0, canvas.width, canvas.height);
  if (!image.bitmap || mode === "solid_color") return;

  const { x, y, w, h } = placement(mode, image.width, image.height, output.w, output.h);
  ctx.imageSmoothingQuality = "high";
  if (mode !== "tile") return ctx.drawImage(image.bitmap, x * sx, y * sy, w * sx, h * sy);

  // One tile in whole canvas pixels, which the pattern's scale corrects to the exact size.
  const tile = new OffscreenCanvas(Math.ceil(w * sx), Math.ceil(h * sy));
  const tileCtx = tile.getContext("2d");
  tileCtx.imageSmoothingQuality = "high";
  tileCtx.drawImage(image.bitmap, 0, 0, tile.width, tile.height);
  ctx.fillStyle = ctx.createPattern(tile, "repeat");
  ctx.scale((w * sx) / tile.width, (h * sy) / tile.height);
  ctx.fillRect(0, 0, (canvas.width * tile.width) / (w * sx), (canvas.height * tile.height) / (h * sy));
  ctx.resetTransform();
}
