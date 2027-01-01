import { ChevronLeft, ChevronRight, Minus, Plus } from "lucide-preact";
import { useEffect, useLayoutEffect, useRef, useState } from "preact/hooks";
import { type PreviewHeaderInfo, PreviewShell } from "./PreviewHeader";
import styles from "./preview.module.css";

interface Props {
  url: string;
  size: number;
  header: PreviewHeaderInfo;
}

interface PdfJsModule {
  GlobalWorkerOptions: { workerSrc: string };
  getDocument: (src: Record<string, unknown>) => { promise: Promise<PdfDoc>; destroy: () => Promise<void> };
}

interface PdfDoc {
  numPages: number;
  getPage: (num: number) => Promise<PdfPage>;
  destroy: () => Promise<void>;
}

interface PdfPage {
  getViewport: (opts: { scale: number }) => { width: number; height: number };
  render: (opts: { canvasContext: CanvasRenderingContext2D; viewport: unknown }) => { promise: Promise<void>; cancel: () => void };
}

interface PageSize {
  width: number;
  height: number;
}

let pdfjsPromise: Promise<PdfJsModule> | null = null;

function loadPdfJs(): Promise<PdfJsModule> {
  if (!pdfjsPromise) {
    // Loaded from /pdfjs/pdf.mjs (copied into dist/pdfjs by the build) so app.js stays tiny.
    const url = "/pdfjs/pdf.mjs";
    pdfjsPromise = import(/* @vite-ignore */ url).then((mod: PdfJsModule) => {
      mod.GlobalWorkerOptions.workerSrc = "/pdfjs/pdf.worker.mjs";
      return mod;
    });
  }
  return pdfjsPromise;
}

interface PageProps {
  doc: PdfDoc;
  num: number;
  scale: number;
  /** Size to reserve until the page itself has been read. */
  guess: PageSize;
  /** Whether the page is in or near view. Other pages keep their space but hold no picture. */
  draw: boolean;
  onSize: () => void;
  onError: (message: string) => void;
}

function PdfPageView({ doc, num, scale, guess, draw, onSize, onError }: PageProps) {
  const ref = useRef<HTMLDivElement>(null);
  const [size, setSize] = useState(guess);

  useEffect(() => {
    const el = ref.current;
    if (!draw || !el) {
      el?.replaceChildren();
      return;
    }
    let cancelled = false;
    let task: ReturnType<PdfPage["render"]> | null = null;
    (async () => {
      try {
        const page = await doc.getPage(num);
        if (cancelled) return;
        const { width, height } = page.getViewport({ scale: 1 });
        setSize((old) => (old.width === width && old.height === height ? old : { width, height }));
        const viewport = page.getViewport({ scale: scale * Math.min(window.devicePixelRatio || 1, 2) });
        const canvas = document.createElement("canvas");
        canvas.width = Math.ceil(viewport.width);
        canvas.height = Math.ceil(viewport.height);
        canvas.className = styles.pdfCanvas;
        const ctx = canvas.getContext("2d");
        if (!ctx) return;
        task = page.render({ canvasContext: ctx, viewport });
        await task.promise;
        // The old picture stays, stretched, until the new one is ready, so zooming does not flash.
        if (!cancelled) el.replaceChildren(canvas);
      } catch (e) {
        if (!cancelled && (e as { name?: string })?.name !== "RenderingCancelledException") {
          onError((e as Error).message || "Failed to render page");
        }
      }
    })();
    return () => {
      cancelled = true;
      task?.cancel();
    };
  }, [doc, num, scale, draw]);

  useLayoutEffect(onSize, [size]);

  return (
    <div
      ref={ref}
      class={styles.pdfPage}
      data-page={num}
      style={{ width: `${Math.ceil(size.width * scale)}px`, height: `${Math.ceil(size.height * scale)}px` }}
    />
  );
}

export function PdfPreview({ url, size, header }: Props) {
  const stageRef = useRef<HTMLDivElement>(null);
  const pagesRef = useRef<HTMLDivElement>(null);
  const [doc, setDoc] = useState<PdfDoc | null>(null);
  const [firstSize, setFirstSize] = useState<PageSize>({ width: 612, height: 792 });
  /** The page being read, and the range of pages in or near view. */
  const [view, setView] = useState({ page: 1, from: 1, to: 1 });
  const pageNum = view.page;
  const [pageInput, setPageInput] = useState("1");
  const [numPages, setNumPages] = useState(0);
  const [zoom, setZoom] = useState<"fit" | number>("fit");
  const [stageWidth, setStageWidth] = useState(0);
  const [error, setError] = useState("");
  const [loading, setLoading] = useState(true);

  useEffect(() => {
    const el = stageRef.current;
    if (!el || typeof ResizeObserver === "undefined") return;
    const ro = new ResizeObserver(([entry]) => {
      setStageWidth(Math.round(entry.contentRect.width));
      look();
    });
    ro.observe(el);
    return () => ro.disconnect();
  }, []);

  useEffect(() => {
    let cancelled = false;
    let loadedTask: ReturnType<PdfJsModule["getDocument"]> | null = null;
    let loadedDoc: PdfDoc | null = null;

    setLoading(true);
    setError("");
    setDoc(null);
    setNumPages(0);
    setView({ page: 1, from: 1, to: 1 });
    setPageInput("1");

    (async () => {
      try {
        const pdfjs = await loadPdfJs();
        if (cancelled) return;
        loadedTask = pdfjs.getDocument({
          url,
          length: size > 0 ? size : undefined,
          rangeChunkSize: 256 * 1024,
          standardFontDataUrl: "/pdfjs/standard_fonts/",
          cMapUrl: "/pdfjs/cmaps/",
          iccUrl: "/pdfjs/iccs/",
          wasmUrl: "/pdfjs/wasm/",
          disableAutoFetch: true,
          disableStream: true,
        });
        loadedDoc = await loadedTask.promise;
        if (cancelled) {
          await loadedDoc.destroy().catch(() => {});
          return;
        }
        const first = await loadedDoc.getPage(1);
        if (cancelled) return;
        const { width, height } = first.getViewport({ scale: 1 });
        setFirstSize({ width, height });
        if (stageRef.current) stageRef.current.scrollTop = 0;
        setDoc(loadedDoc);
        setNumPages(loadedDoc.numPages);
      } catch (e) {
        if (!cancelled) setError((e as Error).message || "Could not load PDF");
      } finally {
        if (!cancelled) setLoading(false);
      }
    })();

    return () => {
      cancelled = true;
      if (loadedTask) void loadedTask.destroy().catch(() => {});
      if (loadedDoc) void loadedDoc.destroy().catch(() => {});
    };
  }, [url, size]);

  const available = Math.max(200, (stageWidth || stageRef.current?.clientWidth || 0) - 16);
  const scale = zoom === "fit" ? Math.min(2.4, available / firstSize.width) : zoom;

  /** The last page whose top is at or above `y`, counted from 1. */
  function pageAt(y: number): number {
    const pages = pagesRef.current?.children;
    let low = 0;
    let high = (pages?.length ?? 1) - 1;
    while (pages && low < high) {
      const mid = Math.ceil((low + high) / 2);
      if ((pages[mid] as HTMLElement).offsetTop <= y) low = mid;
      else high = mid - 1;
    }
    return low + 1;
  }

  /** Notes which page is being read and which are near enough to draw. */
  function look() {
    const stage = stageRef.current;
    if (!stage || !pagesRef.current) return;
    const { scrollTop: top, clientHeight: height } = stage;
    const next = { page: pageAt(top + height / 2), from: pageAt(top - height), to: pageAt(top + 2 * height) };
    setView((old) => (old.page === next.page && old.from === next.from && old.to === next.to ? old : next));
  }

  useEffect(() => setPageInput(String(pageNum)), [pageNum]);

  // Keep the same spot of the same page in view when the scale changes. A fraction of -1 is the very top.
  const spot = useRef({ page: 1, fraction: -1 });
  function onScroll() {
    const stage = stageRef.current;
    if (!stage) return;
    const page = pageAt(stage.scrollTop);
    const el = pagesRef.current?.children[page - 1] as HTMLElement | undefined;
    if (el) spot.current = { page, fraction: (stage.scrollTop - el.offsetTop) / el.offsetHeight };
    look();
  }
  useLayoutEffect(() => {
    const el = pagesRef.current?.children[spot.current.page - 1] as HTMLElement | undefined;
    if (el && stageRef.current) stageRef.current.scrollTop = el.offsetTop + spot.current.fraction * el.offsetHeight;
    look();
  }, [scale]);
  useLayoutEffect(() => {
    spot.current = { page: 1, fraction: -1 };
    look();
  }, [doc]);

  function go(next: number) {
    const clamped = Math.max(1, Math.min(numPages || 1, next));
    const el = pagesRef.current?.children[clamped - 1] as HTMLElement | undefined;
    if (el && stageRef.current) stageRef.current.scrollTop = el.offsetTop - 8;
    setPageInput(String(clamped));
  }

  function stepZoom(delta: number) {
    const cur = scale;
    setZoom(Math.max(0.5, Math.min(3, Math.round((cur + delta) * 10) / 10)));
  }

  const controls = !error && (
    <>
      {numPages > 1 && (
        <div class={styles.inlineGroup}>
          <button type="button" class={styles.iconToolBtn} disabled={pageNum <= 1} aria-label="Previous page" onClick={() => go(pageNum - 1)}>
            <ChevronLeft size={13} />
          </button>
          <input
            class={styles.pageInput}
            aria-label="Page number"
            value={pageInput}
            onInput={(e) => setPageInput(e.currentTarget.value)}
            onKeyDown={(e) => {
              if (e.key === "Enter") {
                e.stopPropagation();
                const parsed = parseInt(pageInput, 10);
                if (Number.isFinite(parsed)) go(parsed);
              }
            }}
            onBlur={() => {
              const parsed = parseInt(pageInput, 10);
              if (Number.isFinite(parsed)) go(parsed);
              else setPageInput(String(pageNum));
            }}
          />
          <span class={styles.meta}>/ {numPages}</span>
          <button type="button" class={styles.iconToolBtn} disabled={pageNum >= numPages} aria-label="Next page" onClick={() => go(pageNum + 1)}>
            <ChevronRight size={13} />
          </button>
        </div>
      )}
      <div class={styles.inlineGroup}>
        <button type="button" class={styles.iconToolBtn} aria-label="Zoom out" onClick={() => stepZoom(-0.2)}>
          <Minus size={12} />
        </button>
        <button type="button" class={styles.toolBtn} aria-pressed={zoom === "fit"} onClick={() => setZoom("fit")}>
          {zoom === "fit" ? "Fit" : `${Math.round(zoom * 100)}%`}
        </button>
        <button type="button" class={styles.iconToolBtn} aria-label="Zoom in" onClick={() => stepZoom(0.2)}>
          <Plus size={12} />
        </button>
      </div>
    </>
  );

  return (
    <PreviewShell
      header={header}
      metaExtra={numPages === 1 ? ["1 page"] : undefined}
      controls={controls}
      showBadge={false}
      compactMeta
    >
      {error ? (
        <div class={styles.center}>
          <div>{error}</div>
          <div style={{ fontSize: 11 }}>Press Enter to open in md-pdf.</div>
        </div>
      ) : (
        <div ref={stageRef} class={styles.pdfStage} onScroll={onScroll}>
          {loading || !doc
            ? <div class={styles.center}>Loading PDF…</div>
            : (
              <div ref={pagesRef} class={styles.pdfPages}>
                {Array.from({ length: numPages }, (_, i) => (
                  <PdfPageView
                    key={i}
                    doc={doc}
                    num={i + 1}
                    scale={scale}
                    guess={firstSize}
                    draw={i + 1 >= view.from && i + 1 <= view.to}
                    onSize={look}
                    onError={setError}
                  />
                ))}
              </div>
            )}
        </div>
      )}
    </PreviewShell>
  );
}
