// Lazy thumbnail grid. Only cards near the viewport decode, at most
// MAX_PARALLEL at a time, and a card's canvas is freed again once it scrolls
// well away, so a folder of thousands of images stays light.

import { computePlacement } from "./swaybg-math.js";
import { formatBytes, probeImage } from "./imageinfo.js";

const THUMB_CSS_W = 240;
const ASPECT = 10 / 16; // thumbnail box is 16:10
const MAX_PARALLEL = 3;
const MARGIN = "320px 0px";

class Queue {
  constructor(limit) {
    this.limit = limit;
    this.active = 0;
    this.waiting = [];
  }

  push(task) {
    this.waiting.push(task);
    this.pump();
  }

  pump() {
    while (this.active < this.limit && this.waiting.length > 0) {
      const task = this.waiting.shift();
      this.active++;
      Promise.resolve()
        .then(task)
        .catch(() => {})
        .finally(() => {
          this.active--;
          this.pump();
        });
    }
  }
}

/**
 * Renders `items` into `container`. `scroller` is the element that scrolls.
 * `onOpen(index)` is called when a card is clicked.
 * Returns { setItems(items), disconnect() }.
 */
export function createThumbGrid({ container, scroller, onOpen, background }) {
  const queue = new Queue(MAX_PARALLEL);
  let observer = null;

  function dpr() {
    return Math.min(window.devicePixelRatio || 1, 2);
  }

  function release(card) {
    const canvas = card.querySelector("canvas");
    canvas.width = 0;
    canvas.height = 0;
    canvas.hidden = true;
    card.querySelector(".thumb-ph").hidden = false;
    card._state = "idle";
  }

  async function load(card) {
    if (!card._wanted || card._state !== "idle") return;
    const item = card._item;
    card._state = "loading";
    const tw = Math.round(THUMB_CSS_W * dpr());
    const th = Math.round(tw * ASPECT);
    try {
      const file = await item.getFile();
      if (!item.size) item.size = file.size;
      if (!item.dims) item.dims = await probeImage(file);
      const dims = item.dims;
      const opts = { imageOrientation: "from-image", resizeQuality: "medium" };
      if (dims && dims.width > tw) opts.resizeWidth = tw;
      const bmp = await createImageBitmap(file, opts);
      const canvas = card.querySelector("canvas");
      canvas.width = tw;
      canvas.height = th;
      const ctx = canvas.getContext("2d");
      ctx.fillStyle = background();
      ctx.fillRect(0, 0, tw, th);
      const p = computePlacement("fill", bmp.width, bmp.height, tw, th);
      ctx.drawImage(bmp, p.dx, p.dy, p.dw, p.dh);
      bmp.close();
      card._state = "ready";
      card.querySelector(".thumb-ph").hidden = true;
      canvas.hidden = false;
      updateMeta(card);
      if (!card._wanted) release(card);
    } catch {
      card._state = "failed";
      card.querySelector(".thumb-ph").textContent = "Cannot preview";
    }
  }

  function updateMeta(card) {
    const item = card._item;
    const dims = item.dims ? `${item.dims.width}×${item.dims.height}` : "—";
    card.querySelector(".thumb-dims").textContent = dims;
    card.querySelector(".thumb-size").textContent = formatBytes(item.size);
  }

  function makeCard(item, index) {
    const card = document.createElement("button");
    card.type = "button";
    card.className = "thumb-card";
    card._item = item;
    card._state = "idle";
    card._wanted = false;
    card.title = item.relPath;

    const box = document.createElement("div");
    box.className = "thumb-box";
    const ph = document.createElement("span");
    ph.className = "thumb-ph";
    ph.textContent = (item.format || "img").toUpperCase();
    const canvas = document.createElement("canvas");
    canvas.hidden = true;
    box.append(ph, canvas);

    const info = document.createElement("div");
    info.className = "thumb-info";
    const name = document.createElement("div");
    name.className = "thumb-name";
    name.textContent = item.relPath;
    const meta = document.createElement("div");
    meta.className = "thumb-meta";
    const dims = document.createElement("span");
    dims.className = "thumb-dims";
    const size = document.createElement("span");
    size.className = "thumb-size";
    meta.append(dims, size);
    info.append(name, meta);
    card.append(box, info);

    card.addEventListener("click", () => onOpen(index));
    return card;
  }

  function disconnect() {
    if (observer) observer.disconnect();
    observer = null;
  }

  function setItems(items) {
    disconnect();
    container.replaceChildren();
    const frag = document.createDocumentFragment();
    const cards = items.map((item, i) => {
      const card = makeCard(item, i);
      frag.appendChild(card);
      return card;
    });
    container.appendChild(frag);
    observer = new IntersectionObserver(
      (entries) => {
        for (const entry of entries) {
          const card = entry.target;
          if (entry.isIntersecting) {
            card._wanted = true;
            if (card._state === "idle") queue.push(() => load(card));
          } else {
            card._wanted = false;
            if (card._state === "ready") release(card);
          }
        }
      },
      { root: scroller, rootMargin: MARGIN }
    );
    for (const card of cards) observer.observe(card);
  }

  return { setItems, disconnect };
}
