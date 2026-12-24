// Lazy thumbnail grid. Only cards near the viewport decode, at most MAX_PARALLEL at a time, and a
// card's canvas is freed again once it scrolls well away, so thousands of images stay light.

import { useEffect, useLayoutEffect, useRef, useState } from "preact/hooks";
import { computePlacement } from "/swaybg-math.js";
import { formatBytes, probeImage } from "/imageinfo.js";
import { decodeBitmap, isTiff, tiffInfo } from "/tiff.js";
import { View } from "./View";
import styles from "./ThumbGrid.module.css";

const THUMB_CSS_W = 240;
const ASPECT = 10 / 16; // thumbnail box is 16:10
const MAX_PARALLEL = 3;
const MARGIN = "320px 0px";

let active = 0;
const waiting: Array<() => Promise<void>> = [];

function enqueue(task: () => Promise<void>) {
  waiting.push(task);
  pump();
}

function pump() {
  while (active < MAX_PARALLEL && waiting.length > 0) {
    active++;
    Promise.resolve()
      .then(waiting.shift()!)
      .catch(() => {})
      .finally(() => {
        active--;
        pump();
      });
  }
}

async function drawThumb(item: any, canvas: HTMLCanvasElement, wanted: () => boolean) {
  const tw = Math.round(THUMB_CSS_W * Math.min(window.devicePixelRatio || 1, 2));
  const th = Math.round(tw * ASPECT);
  const file = await item.getFile();
  if (!item.size) item.size = file.size;
  if (!item.dims) item.dims = isTiff(item.name) ? await tiffInfo(item, "background") : await probeImage(file);
  const { bitmap } = await decodeBitmap(item, { maxSide: tw * 2, resizeWidth: item.dims?.width > tw ? tw : undefined } as any);
  if (wanted()) {
    canvas.width = tw;
    canvas.height = th;
    const ctx = canvas.getContext("2d")!;
    ctx.fillStyle = getComputedStyle(canvas).getPropertyValue("--thumb-bg").trim() || "#18181b";
    ctx.fillRect(0, 0, tw, th);
    const p = computePlacement("fill", bitmap.width, bitmap.height, tw, th);
    ctx.drawImage(bitmap, p.dx, p.dy, p.dw, p.dh);
  }
  bitmap.close();
}

function ThumbCard({ item, observe, onOpen }: any) {
  const card = useRef<HTMLButtonElement>(null);
  const canvas = useRef<HTMLCanvasElement>(null);
  const [visible, setVisible] = useState(false);
  const [status, setStatus] = useState<"idle" | "ready" | "failed">("idle");

  useLayoutEffect(() => observe(card.current, setVisible), [observe]);

  useEffect(() => {
    if (!visible) return undefined;
    let wanted = true;
    const el = canvas.current!;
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

  return (
    <button ref={card} type="button" class={styles.card} data-testid="thumb" title={item.relPath} onClick={onOpen}>
      <div class={styles.box}>
        <span class={styles.placeholder} data-testid="thumb-placeholder" hidden={status === "ready"}>
          {status === "failed" ? "Cannot preview" : (item.format || "img").toUpperCase()}
        </span>
        <canvas ref={canvas} hidden={status !== "ready"} />
      </div>
      <div class={styles.info}>
        <div class={styles.name} data-testid="thumb-name">{item.relPath}</div>
        <div class={styles.meta}>
          <span data-testid="thumb-dims">
            {status === "ready" ? (item.dims ? `${item.dims.width}×${item.dims.height}` : "—") : ""}
          </span>
          <span>{status === "ready" ? formatBytes(item.size) : ""}</span>
        </div>
      </div>
    </button>
  );
}

export function ThumbGrid({ visible, items, status, onOpen }: any) {
  const scroller = useRef<HTMLElement>(null);
  const observer = useRef<IntersectionObserver | null>(null);
  const [observe] = useState(() => {
    const listeners = new Map<Element, (v: boolean) => void>();
    return (element: Element, onChange: (v: boolean) => void) => {
      observer.current ??= new IntersectionObserver(
        (entries) => entries.forEach((e) => listeners.get(e.target)?.(e.isIntersecting)),
        { root: scroller.current, rootMargin: MARGIN },
      );
      listeners.set(element, onChange);
      observer.current.observe(element);
      return () => {
        listeners.delete(element);
        observer.current!.unobserve(element);
      };
    };
  });

  return (
    <View id="view-grid" class={styles.scroller} ref={scroller} active={visible}>
      <div id="grid-status" class={styles.status} hidden={!status}>
        {status}
      </div>
      <div id="thumb-grid" class={styles.grid}>
        {items.map((item: any, i: number) => (
          <ThumbCard
            key={`${i}:${item.folderName}/${item.relPath}`}
            item={item}
            observe={observe}
            onOpen={() => onOpen(i)}
          />
        ))}
      </div>
    </View>
  );
}
