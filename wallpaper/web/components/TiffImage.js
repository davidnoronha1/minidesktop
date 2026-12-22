// A TIFF in the viewer, sharpened progressively. A reduced copy of the whole image fills in first;
// zoomed in past its resolution, the visible region is decoded again at screen resolution and
// laid over it, band by band.

import { html, useEffect, useLayoutEffect, useRef, useState } from "../ui/index.js";
import { tiffDraw } from "../tiff.js";

const BASE_SIDE = 2048;
const MARGIN = 0.2; // extra around the visible region, so that small pans need no decoding
const SETTLE_MS = 150;

/** One decoded region, placed where it belongs under the current zoom and pan. */
function Layer({ item, layer, place, className, onDone, onError }) {
  const canvas = useRef(null);
  useLayoutEffect(() => {
    const abort = new AbortController();
    tiffDraw(item, layer.rect, canvas.current, { signal: abort.signal }).then(
      () => onDone?.(layer.id),
      (err) => err.name !== "AbortError" && onError(err)
    );
    return () => abort.abort();
  }, [layer.id]);
  return html`<canvas ref=${canvas} class=${className} width=${layer.dw} height=${layer.dh} style=${place(layer.rect)}></canvas>`;
}

export function TiffImage({ item, natural, view, stage, onError }) {
  const [layers, setLayers] = useState([]); // the sharp regions: the last finished one and the next
  const [ready, setReady] = useState("");
  const serial = useRef(0);
  const { zoom, x, y } = view; // x, y: the image's top left corner in the stage

  const dpr = window.devicePixelRatio || 1;
  const baseScale = Math.min(1, BASE_SIDE / Math.max(natural.w, natural.h));
  const base = {
    id: 0,
    rect: { x: 0, y: 0, w: natural.w, h: natural.h },
    dw: Math.max(1, Math.round(natural.w * baseScale)),
    dh: Math.max(1, Math.round(natural.h * baseScale)),
  };
  const place = (rect) => ({
    width: `${rect.w * zoom}px`,
    height: `${rect.h * zoom}px`,
    transform: `translate(${x + rect.x * zoom}px, ${y + rect.y * zoom}px)`,
  });

  useEffect(() => {
    const scale = Math.min(1, zoom * dpr); // device pixels per image pixel, at most the file's own
    if (!stage.w || scale <= baseScale * 1.05) return undefined;
    const left = Math.max(0, -x / zoom);
    const top = Math.max(0, -y / zoom);
    const right = Math.min(natural.w, (stage.w - x) / zoom);
    const bottom = Math.min(natural.h, (stage.h - y) / zoom);
    const last = layers[layers.length - 1];
    const covers = last && last.rect.x <= left && last.rect.y <= top &&
      last.rect.x + last.rect.w >= right && last.rect.y + last.rect.h >= bottom;
    if (covers && last.scale >= scale * 0.9 && last.scale <= scale * 2) return undefined;
    const timer = setTimeout(() => {
      const mx = (right - left) * MARGIN;
      const my = (bottom - top) * MARGIN;
      const rx = Math.floor(Math.max(0, left - mx));
      const ry = Math.floor(Math.max(0, top - my));
      const rect = { x: rx, y: ry, w: Math.ceil(Math.min(natural.w, right + mx)) - rx, h: Math.ceil(Math.min(natural.h, bottom + my)) - ry };
      if (rect.w <= 0 || rect.h <= 0) return;
      const next = { id: ++serial.current, rect, scale, dw: Math.max(1, Math.round(rect.w * scale)), dh: Math.max(1, Math.round(rect.h * scale)) };
      // Keep what is finished underneath until the new region is complete.
      setLayers((all) => [...all.filter((l) => l.done).slice(-1), next]);
    }, SETTLE_MS);
    return () => clearTimeout(timer);
  }, [zoom, x, y, stage.w, stage.h, layers]);

  const done = (id) => {
    setReady(String(id));
    setLayers((all) => all.filter((l) => l.id >= id).map((l) => (l.id === id ? { ...l, done: true } : l)));
  };

  // data-ready is the id of the last finished region ("0": only the reduced copy).
  return html`<div id="viewer-tiff" data-ready=${ready}>
    <${Layer} key="base" item=${item} layer=${base} place=${place} className="tiff-base"
      onDone=${() => setReady((r) => r || "0")} onError=${onError} />
    ${layers.map((layer) => html`<${Layer} key=${layer.id} item=${item} layer=${layer} place=${place} className="tiff-detail" onDone=${done} onError=${onError} />`)}
  </div>`;
}
