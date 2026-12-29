// A picture to select a part of, for md-record and md-dialog.

import type { ComponentChildren } from "preact";
import { useRef } from "preact/hooks";
import type { Region } from "../record/src/region";
import styles from "./Picture.module.css";

/** Smaller drags are clicks, which clear the selection. */
const MIN_DRAG = 0.02;

const percent = (part: number) => `${part * 100}%`;

/** Shows `children`, to drag over for a selection. */
export function Picture({ locked, region, onRegion, size, children }: {
  locked?: boolean;
  region: Region | null;
  onRegion: (region: Region | null) => void;
  size: { width: number; height: number };
  children: ComponentChildren;
}) {
  const from = useRef<{ x: number; y: number } | null>(null);

  function point(event: PointerEvent) {
    const box = (event.currentTarget as HTMLElement).getBoundingClientRect();
    const clamp = (n: number) => Math.min(1, Math.max(0, n));
    return { x: clamp((event.clientX - box.left) / box.width), y: clamp((event.clientY - box.top) / box.height) };
  }

  function drag(event: PointerEvent) {
    if (!from.current) return;
    const { x, y } = point(event);
    const width = Math.abs(x - from.current.x), height = Math.abs(y - from.current.y);
    onRegion(width < MIN_DRAG || height < MIN_DRAG ? null
      : { x: Math.min(x, from.current.x), y: Math.min(y, from.current.y), width, height });
  }

  return (
    <div
      className={styles.picture}
      style={{ "--ratio": size.width / size.height }}
      data-locked={locked || undefined}
      onPointerDown={(event) => {
        if (locked || event.button !== 0) return;
        event.currentTarget.setPointerCapture(event.pointerId);
        from.current = point(event);
        onRegion(null);
      }}
      onPointerMove={drag}
      onPointerUp={() => { from.current = null; }}
      onPointerCancel={() => { from.current = null; }}
    >
      {children}
      {region && (
        <div className={styles.region} style={{
          left: percent(region.x), top: percent(region.y), width: percent(region.width), height: percent(region.height),
        }} />
      )}
    </div>
  );
}
