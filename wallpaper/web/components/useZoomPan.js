// Zoom and pan of an image in a stage: fit, exact zoom, drag, wheel, Shift+drag into a region,
// and a crop frame of a given aspect ratio. Positions are offsets from the stage centre.

import { useEvent, useLayoutEffect, useRef, useState } from "../ui/index.js";

const MIN_ZOOM = 0.002; // very large images need tiny zooms to fit
const MAX_ZOOM = 32;
const CENTRE = { x: 0, y: 0 };
const FIT = { mode: "fit", zoom: 1, pan: CENTRE };

const clamp = (v, lo, hi) => Math.max(lo, Math.min(hi, v));

/** The crop frame (the largest rectangle of `aspect` in the stage), else the whole stage. */
function boxOf(stage, aspect) {
  if (!aspect) return stage;
  const w = Math.min(stage.w, stage.h * aspect);
  return { w, h: w / aspect };
}

/** What `view` comes to for this image and stage: the limits applied to its zoom and pan. */
function resolve(view, natural, stage, aspect) {
  const box = boxOf(stage, aspect);
  if (!natural.w) return { ...view, box };
  // Fit never enlarges a small image; a crop frame is always covered.
  let zoom = view.mode === "fit" ? Math.min(1, stage.w / natural.w || 1, stage.h / natural.h || 1) : view.zoom;
  if (aspect) zoom = Math.max(zoom, box.w / natural.w, box.h / natural.h);
  const maxX = Math.max(0, (natural.w * zoom - box.w) / 2);
  const maxY = Math.max(0, (natural.h * zoom - box.h) / 2);
  return { mode: view.mode, zoom, pan: { x: clamp(view.pan.x, -maxX, maxX), y: clamp(view.pan.y, -maxY, maxY) }, box };
}

/** Zoom to `next`, keeping the point `at` where it is. */
function zoomed(current, next, at = CENTRE, mode = "custom") {
  const zoom = clamp(next, MIN_ZOOM, MAX_ZOOM);
  const k = zoom / current.zoom;
  return { mode, zoom, pan: { x: at.x - (at.x - current.pan.x) * k, y: at.y - (at.y - current.pan.y) * k } };
}

export function useZoomPan(stageRef, natural) {
  const [stage, setStage] = useState({ w: 0, h: 0 });
  const [view, setView] = useState(FIT);
  const [aspect, setAspect] = useState(null); // width / height of the crop frame, or null
  // The gesture lives in a ref, since pointer events can arrive faster than re-renders:
  // { from, pan } while panning, { from, to, select: true } while Shift+dragging.
  const gesture = useRef(null);
  const [, setRevision] = useState(0);
  const setGesture = (next) => {
    gesture.current = next;
    setRevision((n) => n + 1);
  };

  useLayoutEffect(() => {
    const el = stageRef.current;
    const measure = () => setStage({ w: el.clientWidth, h: el.clientHeight });
    const observer = new ResizeObserver(measure);
    observer.observe(el);
    return () => observer.disconnect();
  }, []);

  const current = resolve(view, natural, stage, aspect);
  const change = (fn) => setView((v) => fn(resolve(v, natural, stage, aspect)));

  const fromCentre = (e) => {
    const r = stageRef.current.getBoundingClientRect();
    return { x: e.clientX - r.left - r.width / 2, y: e.clientY - r.top - r.height / 2 };
  };

  const pannable = natural.w > 0 && (natural.w * current.zoom > current.box.w + 0.5 || natural.h * current.zoom > current.box.h + 0.5);

  useEvent(stageRef, "wheel", (e) => {
    if (!natural.w) return;
    e.preventDefault();
    const at = fromCentre(e);
    change((c) => zoomed(c, c.zoom * Math.exp(-e.deltaY * 0.0015), at));
  }, { passive: false });

  function zoomToSelection({ from, to }) {
    const w = Math.abs(to.x - from.x);
    const h = Math.abs(to.y - from.y);
    if (w < 8 || h < 8) return;
    change((c) => {
      const zoom = Math.min(MAX_ZOOM, c.zoom * Math.min(c.box.w / w, c.box.h / h));
      const k = zoom / c.zoom;
      return { mode: "custom", zoom, pan: { x: (c.pan.x - (from.x + to.x) / 2) * k, y: (c.pan.y - (from.y + to.y) / 2) * k } };
    });
  }

  const handlers = {
    onPointerDown(e) {
      if (e.button !== 0 || !natural.w || (!e.shiftKey && !pannable)) return;
      e.currentTarget.setPointerCapture(e.pointerId);
      const from = fromCentre(e);
      setGesture(e.shiftKey ? { from, to: from, select: true } : { from, pan: current.pan });
    },
    onPointerMove(e) {
      const g = gesture.current;
      if (!g) return;
      const at = fromCentre(e);
      if (g.select) setGesture({ ...g, to: at });
      else change((c) => ({ ...c, pan: { x: g.pan.x + at.x - g.from.x, y: g.pan.y + at.y - g.from.y } }));
    },
    onPointerUp(e) {
      const g = gesture.current;
      if (g?.select) zoomToSelection({ from: g.from, to: fromCentre(e) });
      setGesture(null);
    },
    onPointerCancel() {
      setGesture(null);
    },
  };

  const selection = gesture.current?.select ? gesture.current : null;
  const drag = gesture.current && !selection;
  const width = natural.w * current.zoom;
  const height = natural.h * current.zoom;
  const place = (w, h, x, y) => ({ width: `${w}px`, height: `${h}px`, transform: `translate(${x}px, ${y}px)` });

  return {
    handlers,
    stageClass: `viewer-stage${pannable ? " pannable" : ""}${drag ? " panning" : ""}`,
    imageStyle: natural.w ? place(width, height, (stage.w - width) / 2 + current.pan.x, (stage.h - height) / 2 + current.pan.y) : {},
    frameStyle: aspect ? place(current.box.w, current.box.h, (stage.w - current.box.w) / 2, (stage.h - current.box.h) / 2) : null,
    selectionStyle: selection
      ? place(
          Math.abs(selection.to.x - selection.from.x),
          Math.abs(selection.to.y - selection.from.y),
          stage.w / 2 + Math.min(selection.from.x, selection.to.x),
          stage.h / 2 + Math.min(selection.from.y, selection.to.y)
        )
      : null,
    stage,
    view: { zoom: current.zoom, x: (stage.w - width) / 2 + current.pan.x, y: (stage.h - height) / 2 + current.pan.y },
    percent: Math.round(current.zoom * 100),
    cropping: Boolean(aspect),
    /** The framed part of the image in image pixels, or null outside crop mode. */
    cropRect:
      aspect && natural.w
        ? {
            sx: (natural.w - current.box.w / current.zoom) / 2 - current.pan.x / current.zoom,
            sy: (natural.h - current.box.h / current.zoom) / 2 - current.pan.y / current.zoom,
            sw: current.box.w / current.zoom,
            sh: current.box.h / current.zoom,
          }
        : null,
    fit: () => setView(FIT),
    actual: () => change((c) => zoomed(c, 1, CENTRE, "actual")),
    zoomBy: (factor) => change((c) => zoomed(c, c.zoom * factor)),
    setPercent: (percent) => percent > 0 && change((c) => zoomed(c, percent / 100)),
    /** Enters crop mode with the given frame aspect, or leaves it with null. */
    setCrop(next) {
      setAspect(next);
      setView(FIT);
    },
  };
}
