// Lazy thumbnail grid. Only cards near the viewport decode, at most MAX_PARALLEL at a time, and a
// card's canvas is freed again once it scrolls well away, so thousands of images stay light.

import { html, useEffect, useLayoutEffect, useRef, useState } from "../ui/index.js";
import { computePlacement } from "../swaybg-math.js";
import { formatBytes, probeImage } from "../imageinfo.js";
import { decodeBitmap, isTiff, tiffInfo } from "../tiff.js";

const THUMB_CSS_W = 240;
const ASPECT = 10 / 16; // thumbnail box is 16:10
const MAX_PARALLEL = 3;
const MARGIN = "320px 0px";

let active = 0;
const waiting = [];

function enqueue(task) {
  waiting.push(task);
  pump();
}

function pump() {
  while (active < MAX_PARALLEL && waiting.length > 0) {
    active++;
    Promise.resolve()
      .then(waiting.shift())
      .catch(() => {})
      .finally(() => {
        active--;
        pump();
      });
  }
}

/** Draws `item`'s thumbnail into `canvas` and fills in its size and dimensions. */
async function drawThumb(item, canvas, wanted) {
  const tw = Math.round(THUMB_CSS_W * Math.min(window.devicePixelRatio || 1, 2));
  const th = Math.round(tw * ASPECT);
  const file = await item.getFile();
  if (!item.size) item.size = file.size;
  if (!item.dims) item.dims = isTiff(item.name) ? await tiffInfo(item, "background") : await probeImage(file);
  // Twice the thumbnail width, for a TIFF, so that tall and wide images stay sharp when cropped.
  const { bitmap } = await decodeBitmap(item, { maxSide: tw * 2, resizeWidth: item.dims?.width > tw ? tw : undefined });
  if (wanted()) {
    canvas.width = tw;
    canvas.height = th;
    const ctx = canvas.getContext("2d");
    ctx.fillStyle = getComputedStyle(canvas).getPropertyValue("--thumb-bg").trim() || "#1e1e2e";
    ctx.fillRect(0, 0, tw, th);
    const p = computePlacement("fill", bitmap.width, bitmap.height, tw, th);
    ctx.drawImage(bitmap, p.dx, p.dy, p.dw, p.dh);
  }
  bitmap.close();
}

function ThumbCard({ item, observe, onOpen }) {
  const card = useRef(null);
  const canvas = useRef(null);
  const [visible, setVisible] = useState(false);
  const [status, setStatus] = useState("idle"); // "idle" | "ready" | "failed"

  useLayoutEffect(() => observe(card.current, setVisible), [observe]);

  useEffect(() => {
    if (!visible) return undefined;
    let wanted = true;
    const el = canvas.current; // the ref is already empty if the card is removed
    enqueue(async () => {
      if (!wanted) return;
      try {
        await drawThumb(item, el, () => wanted);
        if (wanted) setStatus("ready");
      } catch {
        if (wanted) setStatus("failed");
      }
    });
    return () => {
      wanted = false;
      el.width = 0;
      el.height = 0;
      setStatus((s) => (s === "failed" ? s : "idle"));
    };
  }, [visible, item]);

  return html`<button ref=${card} type="button" class="thumb-card" title=${item.relPath} onClick=${onOpen}>
    <div class="thumb-box">
      <span class="thumb-ph" hidden=${status === "ready"}>${status === "failed" ? "Cannot preview" : (item.format || "img").toUpperCase()}</span>
      <canvas ref=${canvas} hidden=${status !== "ready"}></canvas>
    </div>
    <div class="thumb-info">
      <div class="thumb-name">${item.relPath}</div>
      <div class="thumb-meta">
        <span class="thumb-dims">${status === "ready" ? (item.dims ? `${item.dims.width}×${item.dims.height}` : "—") : ""}</span>
        <span class="thumb-size">${status === "ready" ? formatBytes(item.size) : ""}</span>
      </div>
    </div>
  </button>`;
}

export function ThumbGrid({ visible, items, status, onOpen }) {
  const scroller = useRef(null);
  const observer = useRef(null);
  // One IntersectionObserver for all cards: observe(element, onChange) returns the unobserve.
  const [observe] = useState(() => {
    const listeners = new Map();
    return (element, onChange) => {
      observer.current ??= new IntersectionObserver(
        (entries) => entries.forEach((e) => listeners.get(e.target)?.(e.isIntersecting)),
        { root: scroller.current, rootMargin: MARGIN }
      );
      listeners.set(element, onChange);
      observer.current.observe(element);
      return () => {
        listeners.delete(element);
        observer.current.unobserve(element);
      };
    };
  });

  return html`<main id="view-grid" class="view" ref=${scroller} hidden=${!visible}>
    <div id="grid-status" class="status-msg" hidden=${!status}>${status}</div>
    <div id="thumb-grid" class="thumb-grid">
      ${items.map((item, i) => html`<${ThumbCard} key=${`${i}:${item.folderName}/${item.relPath}`} item=${item} observe=${observe} onOpen=${() => onOpen(i)} />`)}
    </div>
  </main>`;
}
