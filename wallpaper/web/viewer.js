// Large single-image view: fit, 100%, zoom, drag-to-pan, Shift+drag to zoom into a region, and
// a crop mode that frames the part of the image to keep at a given aspect ratio.
// The image is an object URL, revoked as soon as the next image replaces it.

const MIN_ZOOM = 0.02;
const MAX_ZOOM = 32;

export function createViewer({ stage, img, frame, selection, onLoaded, onError, onView }) {
  let url = null;
  let natural = { w: 0, h: 0 };
  let zoom = 1;
  let mode = "fit"; // "fit" | "actual" | "custom"
  let pan = { x: 0, y: 0 }; // offset of the image centre from the stage centre
  let loadSeq = 0;
  let aspect = null; // width / height of the crop frame, or null outside crop mode

  function stageSize() {
    return { w: stage.clientWidth, h: stage.clientHeight };
  }

  function fitZoom() {
    const s = stageSize();
    if (!natural.w || !natural.h) return 1;
    // Fit never enlarges a small image.
    return Math.min(1, s.w / natural.w, s.h / natural.h);
  }

  /** The crop frame: the largest rectangle of the crop aspect, centred in the stage. */
  function frameSize() {
    const s = stageSize();
    const w = Math.min(s.w, s.h * aspect);
    return { w, h: w / aspect };
  }

  /** In crop mode the image always covers the frame, so a crop never includes empty space. */
  function coverZoom() {
    const f = frameSize();
    return Math.max(f.w / natural.w, f.h / natural.h);
  }

  /** The framed part of the image, in image pixels. */
  function cropRect() {
    if (!aspect || !natural.w) return null;
    const f = frameSize();
    const sw = f.w / zoom;
    const sh = f.h / zoom;
    return { sx: (natural.w - sw) / 2 - pan.x / zoom, sy: (natural.h - sh) / 2 - pan.y / zoom, sw, sh };
  }

  function layout() {
    if (!natural.w) return;
    if (mode === "fit") zoom = fitZoom();
    if (aspect) zoom = Math.max(zoom, coverZoom());
    const s = stageSize();
    // Panning stops where the image edge meets the stage edge, or the crop frame's.
    const box = aspect ? frameSize() : s;
    const w = natural.w * zoom;
    const h = natural.h * zoom;
    const maxX = Math.max(0, (w - box.w) / 2);
    const maxY = Math.max(0, (h - box.h) / 2);
    pan.x = Math.max(-maxX, Math.min(maxX, pan.x));
    pan.y = Math.max(-maxY, Math.min(maxY, pan.y));
    const x = (s.w - w) / 2 + pan.x;
    const y = (s.h - h) / 2 + pan.y;
    img.style.width = `${w}px`;
    img.style.height = `${h}px`;
    img.style.transform = `translate(${x}px, ${y}px)`;
    stage.classList.toggle("pannable", w > box.w + 0.5 || h > box.h + 0.5);
    frame.hidden = !aspect;
    if (aspect) {
      frame.style.width = `${box.w}px`;
      frame.style.height = `${box.h}px`;
      frame.style.transform = `translate(${(s.w - box.w) / 2}px, ${(s.h - box.h) / 2}px)`;
    }
    onView({ percent: Math.round(zoom * 100), crop: cropRect() });
  }

  // `at` is the point that stays put, as an offset from the stage centre.
  function setZoom(next, nextMode = "custom", at = { x: 0, y: 0 }) {
    const floor = aspect && natural.w ? coverZoom() : MIN_ZOOM;
    const clamped = Math.max(floor, Math.min(MAX_ZOOM, next));
    const k = clamped / zoom;
    pan = { x: at.x - (at.x - pan.x) * k, y: at.y - (at.y - pan.y) * k };
    zoom = clamped;
    mode = nextMode;
    layout();
  }

  async function show(item) {
    const seq = ++loadSeq;
    natural = { w: 0, h: 0 };
    mode = "fit";
    pan = { x: 0, y: 0 };
    aspect = null;
    frame.hidden = true;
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

  /** A pointer position as an offset from the stage centre. */
  function fromCentre(e) {
    const r = stage.getBoundingClientRect();
    return { x: e.clientX - r.left - r.width / 2, y: e.clientY - r.top - r.height / 2 };
  }

  /** Zooms so that the selected rectangle fills the stage (or the crop frame). */
  function zoomToSelection(a, b) {
    const w = Math.abs(b.x - a.x);
    const h = Math.abs(b.y - a.y);
    if (w < 8 || h < 8) return;
    const target = aspect ? frameSize() : stageSize();
    const next = Math.min(MAX_ZOOM, zoom * Math.min(target.w / w, target.h / h));
    const k = next / zoom;
    pan = { x: (pan.x - (a.x + b.x) / 2) * k, y: (pan.y - (a.y + b.y) / 2) * k };
    zoom = next;
    mode = "custom";
    layout();
  }

  function drawSelection(a, b) {
    const s = stageSize();
    selection.hidden = false;
    selection.style.width = `${Math.abs(b.x - a.x)}px`;
    selection.style.height = `${Math.abs(b.y - a.y)}px`;
    selection.style.transform = `translate(${s.w / 2 + Math.min(a.x, b.x)}px, ${s.h / 2 + Math.min(a.y, b.y)}px)`;
  }

  // Dragging pans when the image is larger than the stage; Shift+drag selects a region.
  let drag = null;
  let select = null;
  stage.addEventListener("pointerdown", (e) => {
    if (e.button !== 0 || !natural.w) return;
    if (e.shiftKey) {
      select = fromCentre(e);
      stage.setPointerCapture(e.pointerId);
      return;
    }
    if (!stage.classList.contains("pannable")) return;
    drag = { x: e.clientX, y: e.clientY, px: pan.x, py: pan.y };
    stage.setPointerCapture(e.pointerId);
    stage.classList.add("panning");
  });
  stage.addEventListener("pointermove", (e) => {
    if (select) drawSelection(select, fromCentre(e));
    if (!drag) return;
    pan = { x: drag.px + (e.clientX - drag.x), y: drag.py + (e.clientY - drag.y) };
    layout();
  });
  const endDrag = (e) => {
    if (select && e.type === "pointerup") zoomToSelection(select, fromCentre(e));
    select = null;
    selection.hidden = true;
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
      setZoom(zoom * Math.exp(-e.deltaY * 0.0015), "custom", fromCentre(e));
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
    setPercent: (percent) => (percent > 0 ? setZoom(percent / 100) : layout()),
    /** Enters crop mode with the given frame aspect (width / height), or leaves it with null. */
    setCrop(next) {
      aspect = next;
      pan = { x: 0, y: 0 };
      mode = "fit";
      layout();
    },
    cropRect,
    get zoom() {
      return zoom;
    },
    get mode() {
      return mode;
    },
  };
}
