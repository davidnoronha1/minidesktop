// Large single-image view: fit, 100%, zoom and drag-to-pan.
// The image is an object URL, revoked as soon as the next image replaces it.

const MIN_ZOOM = 0.02;
const MAX_ZOOM = 32;

export function createViewer({ stage, img, onLoaded, onError }) {
  let url = null;
  let natural = { w: 0, h: 0 };
  let zoom = 1;
  let mode = "fit"; // "fit" | "actual" | "custom"
  let pan = { x: 0, y: 0 }; // offset of the image centre from the stage centre
  let loadSeq = 0;

  function stageSize() {
    return { w: stage.clientWidth, h: stage.clientHeight };
  }

  function fitZoom() {
    const s = stageSize();
    if (!natural.w || !natural.h) return 1;
    // Fit never enlarges a small image.
    return Math.min(1, s.w / natural.w, s.h / natural.h);
  }

  function layout() {
    if (!natural.w) return;
    if (mode === "fit") zoom = fitZoom();
    const s = stageSize();
    const w = natural.w * zoom;
    const h = natural.h * zoom;
    const maxX = Math.max(0, (w - s.w) / 2);
    const maxY = Math.max(0, (h - s.h) / 2);
    pan.x = Math.max(-maxX, Math.min(maxX, pan.x));
    pan.y = Math.max(-maxY, Math.min(maxY, pan.y));
    const x = (s.w - w) / 2 + pan.x;
    const y = (s.h - h) / 2 + pan.y;
    img.style.width = `${w}px`;
    img.style.height = `${h}px`;
    img.style.transform = `translate(${x}px, ${y}px)`;
    stage.classList.toggle("pannable", w > s.w || h > s.h);
  }

  function setZoom(next, nextMode = "custom") {
    zoom = Math.max(MIN_ZOOM, Math.min(MAX_ZOOM, next));
    mode = nextMode;
    layout();
  }

  async function show(item) {
    const seq = ++loadSeq;
    natural = { w: 0, h: 0 };
    mode = "fit";
    pan = { x: 0, y: 0 };
    img.hidden = true;
    try {
      const blob = await item.getFile();
      if (seq !== loadSeq) return;
      if (url) URL.revokeObjectURL(url);
      url = URL.createObjectURL(blob);
      await new Promise((resolve, reject) => {
        img.onload = () => resolve();
        img.onerror = () => reject(new Error("the browser cannot decode this file"));
        img.src = url;
      });
      if (seq !== loadSeq) return;
      natural = { w: img.naturalWidth, h: img.naturalHeight };
      img.hidden = false;
      layout();
      onLoaded({ width: natural.w, height: natural.h, size: blob.size });
    } catch (err) {
      if (seq !== loadSeq) return;
      onError(err);
    }
  }

  function clear() {
    loadSeq++;
    if (url) URL.revokeObjectURL(url);
    url = null;
    img.removeAttribute("src");
    img.hidden = true;
    natural = { w: 0, h: 0 };
  }

  // Dragging pans when the image is larger than the stage.
  let drag = null;
  stage.addEventListener("pointerdown", (e) => {
    if (!stage.classList.contains("pannable") || e.button !== 0) return;
    drag = { x: e.clientX, y: e.clientY, px: pan.x, py: pan.y };
    stage.setPointerCapture(e.pointerId);
    stage.classList.add("panning");
  });
  stage.addEventListener("pointermove", (e) => {
    if (!drag) return;
    pan = { x: drag.px + (e.clientX - drag.x), y: drag.py + (e.clientY - drag.y) };
    layout();
  });
  const endDrag = () => {
    drag = null;
    stage.classList.remove("panning");
  };
  stage.addEventListener("pointerup", endDrag);
  stage.addEventListener("pointercancel", endDrag);

  stage.addEventListener(
    "wheel",
    (e) => {
      if (!natural.w) return;
      e.preventDefault();
      setZoom(zoom * Math.exp(-e.deltaY * 0.0015));
    },
    { passive: false }
  );

  new ResizeObserver(() => {
    if (natural.w) layout();
  }).observe(stage);

  return {
    show,
    clear,
    fit: () => setZoom(fitZoom(), "fit"),
    actual: () => setZoom(1, "actual"),
    zoomBy: (factor) => setZoom(zoom * factor),
    get zoom() {
      return zoom;
    },
    get mode() {
      return mode;
    },
  };
}
