// Zoom and pan of an image in a stage.

import { useEvent } from "@aerogel/ui";
import { useLayoutEffect, useRef, useState } from "preact/hooks";

const MIN_ZOOM = 0.002;
const MAX_ZOOM = 32;
const CENTRE = { x: 0, y: 0 };
const FIT = { mode: "fit", zoom: 1, pan: CENTRE };

const clamp = (v: number, lo: number, hi: number) => Math.max(lo, Math.min(hi, v));

function boxOf(stage: { w: number; h: number }, aspect: number | null) {
  if (!aspect) return stage;
  const w = Math.min(stage.w, stage.h * aspect);
  return { w, h: w / aspect };
}

function resolve(view: any, natural: any, stage: any, aspect: number | null) {
  const box = boxOf(stage, aspect);
  if (!natural.w) return { ...view, box };
  let zoom = view.mode === "fit" ? Math.min(1, stage.w / natural.w || 1, stage.h / natural.h || 1) : view.zoom;
  if (aspect) zoom = Math.max(zoom, box.w / natural.w, box.h / natural.h);
  const maxX = Math.max(0, (natural.w * zoom - box.w) / 2);
  const maxY = Math.max(0, (natural.h * zoom - box.h) / 2);
  return { mode: view.mode, zoom, pan: { x: clamp(view.pan.x, -maxX, maxX), y: clamp(view.pan.y, -maxY, maxY) }, box };
}

function zoomed(current: any, next: number, at = CENTRE) {
  const zoom = clamp(next, MIN_ZOOM, MAX_ZOOM);
  const k = zoom / current.zoom;
  return { mode: "custom", zoom, pan: { x: at.x - (at.x - current.pan.x) * k, y: at.y - (at.y - current.pan.y) * k } };
}

export function useZoomPan(stageRef: any, natural: any) {
  const [stage, setStage] = useState({ w: 0, h: 0 });
  const [view, setView] = useState(FIT);
  const [aspect, setAspect] = useState<number | null>(null);
  const gesture = useRef<any>(null);
  const [, setRevision] = useState(0);
  const setGesture = (next: any) => {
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
  const change = (fn: (c: any) => any) => setView((v) => fn(resolve(v, natural, stage, aspect)));

  const fromCentre = (e: any) => {
    const r = stageRef.current.getBoundingClientRect();
    return { x: e.clientX - r.left - r.width / 2, y: e.clientY - r.top - r.height / 2 };
  };

  const pannable =
    natural.w > 0 && (natural.w * current.zoom > current.box.w + 0.5 || natural.h * current.zoom > current.box.h + 0.5);

  useEvent(
    stageRef,
    "wheel",
    (e: WheelEvent) => {
      if (!natural.w) return;
      e.preventDefault();
      const at = fromCentre(e);
      change((c) => zoomed(c, c.zoom * Math.exp(-e.deltaY * 0.0015), at));
    },
    { passive: false },
  );

  function zoomToSelection({ from, to }: any) {
    const w = Math.abs(to.x - from.x);
    const h = Math.abs(to.y - from.y);
    if (w < 8 || h < 8) return;
    change((c) => {
      const zoom = Math.min(MAX_ZOOM, c.zoom * Math.min(c.box.w / w, c.box.h / h));
      const k = zoom / c.zoom;
      return {
        mode: "custom",
        zoom,
        pan: { x: (c.pan.x - (from.x + to.x) / 2) * k, y: (c.pan.y - (from.y + to.y) / 2) * k },
      };
    });
  }

  const handlers = {
    onPointerDown(e: any) {
      if (e.button !== 0 || !natural.w || (!e.shiftKey && !pannable)) return;
      e.currentTarget.setPointerCapture(e.pointerId);
      const from = fromCentre(e);
      setGesture(e.shiftKey ? { from, to: from, select: true } : { from, pan: current.pan });
    },
    onPointerMove(e: any) {
      const g = gesture.current;
      if (!g) return;
      const at = fromCentre(e);
      if (g.select) setGesture({ ...g, to: at });
      else change((c) => ({ ...c, pan: { x: g.pan.x + at.x - g.from.x, y: g.pan.y + at.y - g.from.y } }));
    },
    onPointerUp(e: any) {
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
  const place = (w: number, h: number, x: number, y: number) => ({
    width: `${w}px`,
    height: `${h}px`,
    transform: `translate(${x}px, ${y}px)`,
  });

  return {
    handlers,
    pannable,
    panning: Boolean(drag),
    imageStyle: natural.w
      ? place(width, height, (stage.w - width) / 2 + current.pan.x, (stage.h - height) / 2 + current.pan.y)
      : {},
    frameStyle: aspect
      ? place(current.box.w, current.box.h, (stage.w - current.box.w) / 2, (stage.h - current.box.h) / 2)
      : null,
    selectionStyle: selection
      ? place(
          Math.abs(selection.to.x - selection.from.x),
          Math.abs(selection.to.y - selection.from.y),
          stage.w / 2 + Math.min(selection.from.x, selection.to.x),
          stage.h / 2 + Math.min(selection.from.y, selection.to.y),
        )
      : null,
    stage,
    view: {
      zoom: current.zoom,
      x: (stage.w - width) / 2 + current.pan.x,
      y: (stage.h - height) / 2 + current.pan.y,
    },
    percent: Math.round(current.zoom * 100),
    cropping: Boolean(aspect),
    cropRegion:
      aspect && natural.w
        ? {
            x: (natural.w - current.box.w / current.zoom) / 2 - current.pan.x / current.zoom,
            y: (natural.h - current.box.h / current.zoom) / 2 - current.pan.y / current.zoom,
            w: current.box.w / current.zoom,
            h: current.box.h / current.zoom,
          }
        : null,
    fit: () => setView(FIT),
    actual: () => change((c) => zoomed(c, 1)),
    zoomIn: () => change((c) => zoomed(c, c.zoom * 1.25)),
    zoomOut: () => change((c) => zoomed(c, c.zoom / 1.25)),
    setPercent: (percent: number) => percent > 0 && change((c) => zoomed(c, percent / 100)),
    setCrop(next: number | null) {
      setAspect(next);
      setView(FIT);
    },
  };
}

export type ZoomPan = ReturnType<typeof useZoomPan>;
