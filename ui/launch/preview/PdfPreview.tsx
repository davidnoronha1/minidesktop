import { ChevronLeft, ChevronRight, Minus, Plus } from "lucide-preact";
import { useEffect, useRef, useState } from "preact/hooks";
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

export function PdfPreview({ url, size, header }: Props) {
  const stageRef = useRef<HTMLDivElement>(null);
  const canvasRef = useRef<HTMLCanvasElement>(null);
  const [doc, setDoc] = useState<PdfDoc | null>(null);
  const [pageNum, setPageNum] = useState(1);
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
    setPageNum(1);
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
          disableAutoFetch: true,
          disableStream: true,
        });
        loadedDoc = await loadedTask.promise;
        if (cancelled) {
          await loadedDoc.destroy().catch(() => {});
          return;
        }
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

  useEffect(() => {
    if (!doc || !canvasRef.current || !stageRef.current) return;
    let cancelled = false;
    let renderTask: { promise: Promise<void>; cancel: () => void } | null = null;

    (async () => {
      try {
        const page = await doc.getPage(pageNum);
        if (cancelled || !canvasRef.current || !stageRef.current) return;
        const base = page.getViewport({ scale: 1 });
        const stageW = Math.max(200, (stageWidth || stageRef.current.clientWidth) - 16);
        const scale = zoom === "fit" ? Math.min(2.4, stageW / base.width) : zoom;
        const dpr = Math.min(window.devicePixelRatio || 1, 2);
        const cssViewport = page.getViewport({ scale });
        const renderViewport = page.getViewport({ scale: scale * dpr });

        const canvas = canvasRef.current;
        canvas.width = Math.ceil(renderViewport.width);
        canvas.height = Math.ceil(renderViewport.height);
        canvas.style.width = `${Math.ceil(cssViewport.width)}px`;
        canvas.style.height = `${Math.ceil(cssViewport.height)}px`;

        const ctx = canvas.getContext("2d");
        if (!ctx) return;
        renderTask = page.render({ canvasContext: ctx, viewport: renderViewport });
        await renderTask.promise;
      } catch (e) {
        if (!cancelled && (e as { name?: string })?.name !== "RenderingCancelledException") {
          setError((e as Error).message || "Failed to render page");
        }
      }
    })();

    return () => {
      cancelled = true;
      renderTask?.cancel();
    };
  }, [doc, pageNum, zoom, stageWidth]);

  function go(next: number) {
    const clamped = Math.max(1, Math.min(numPages || 1, next));
    setPageNum(clamped);
    setPageInput(String(clamped));
  }

  function stepZoom(delta: number) {
    const cur = zoom === "fit" ? 1 : zoom;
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
        <div ref={stageRef} class={styles.pdfStage}>
          {loading
            ? <div class={styles.center}>Loading PDF…</div>
            : <canvas ref={canvasRef} class={styles.pdfCanvas} />}
        </div>
      )}
    </PreviewShell>
  );
}
