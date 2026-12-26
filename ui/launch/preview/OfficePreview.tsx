import { ChevronLeft, ChevronRight } from "lucide-preact";
import { useEffect, useRef, useState } from "preact/hooks";
import {
  colLetter,
  type DocxBlock,
  type DocxDocument,
  type DocxRun,
  parseDocx,
  parsePptx,
  parseXlsx,
  parseZip,
  type PptxDeck,
  type XlsxSheet,
} from "./ooxml";
import { type PreviewHeaderInfo, PreviewShell } from "./PreviewHeader";
import styles from "./preview.module.css";

interface Props {
  url: string;
  name: string;
  fallbackText: string;
  header: PreviewHeaderInfo;
}

type State =
  | { kind: "loading" }
  | { kind: "xlsx"; sheets: XlsxSheet[] }
  | { kind: "docx"; doc: DocxDocument }
  | { kind: "pptx"; deck: PptxDeck }
  | { kind: "fallback"; reason?: string };

function renderRuns(runs: DocxRun[]) {
  return runs.map((run, i) => {
    const style: Record<string, string> = {};
    if (run.bold) style.fontWeight = "700";
    if (run.italic) style.fontStyle = "italic";
    if (run.underline && run.strike) style.textDecoration = "underline line-through";
    else if (run.underline) style.textDecoration = "underline";
    else if (run.strike) style.textDecoration = "line-through";
    if (run.color) style.color = run.color;
    const node = <span key={i} style={style}>{run.text}</span>;
    return run.href
      ? <a key={i} href={run.href} target="_blank" rel="noreferrer">{node}</a>
      : node;
  });
}

function renderDocxBlocks(blocks: DocxBlock[]) {
  const out: preact.ComponentChildren[] = [];
  let i = 0;
  while (i < blocks.length) {
    const b = blocks[i];
    if (b.type === "list-item") {
      const ordered = b.ordered;
      const items: DocxBlock[] = [];
      while (i < blocks.length && blocks[i].type === "list-item" && (blocks[i] as { ordered: boolean }).ordered === ordered) {
        items.push(blocks[i++]);
      }
      const li = items.map((it, k) => <li key={k}>{renderRuns((it as { runs: DocxRun[] }).runs)}</li>);
      out.push(ordered ? <ol key={`ol-${i}`}>{li}</ol> : <ul key={`ul-${i}`}>{li}</ul>);
      continue;
    }
    if (b.type === "heading") {
      if (b.level === 1) out.push(<h1 key={i}>{renderRuns(b.runs)}</h1>);
      else if (b.level === 2) out.push(<h2 key={i}>{renderRuns(b.runs)}</h2>);
      else if (b.level === 3) out.push(<h3 key={i}>{renderRuns(b.runs)}</h3>);
      else out.push(<h4 key={i}>{renderRuns(b.runs)}</h4>);
    } else if (b.type === "paragraph") {
      out.push(<p key={i}>{renderRuns(b.runs)}</p>);
    } else if (b.type === "image") {
      out.push(<img key={i} src={b.src} alt={b.alt} />);
    } else if (b.type === "table") {
      out.push(
        <table key={i}>
          <tbody>
            {b.rows.map((row, ri) => (
              <tr key={ri}>
                {row.map((cell, ci) => <td key={ci}>{renderDocxBlocks(cell)}</td>)}
              </tr>
            ))}
          </tbody>
        </table>,
      );
    }
    i++;
  }
  return out;
}

function SlideStage({ deck, slideIdx }: { deck: PptxDeck; slideIdx: number }) {
  const stageRef = useRef<HTMLDivElement>(null);
  const [box, setBox] = useState<{ w: number; h: number }>({ w: 0, h: 0 });

  useEffect(() => {
    const el = stageRef.current;
    if (!el) return;
    const measure = () => {
      const rect = el.getBoundingClientRect();
      const pad = 16;
      const availW = Math.max(120, rect.width - pad);
      const availH = Math.max(80, rect.height - pad);
      const ratio = deck.width / deck.height;
      let w = availW;
      let h = w / ratio;
      if (h > availH) {
        h = availH;
        w = h * ratio;
      }
      setBox({ w: Math.round(w), h: Math.round(h) });
    };
    measure();
    if (typeof ResizeObserver === "undefined") return;
    const ro = new ResizeObserver(measure);
    ro.observe(el);
    return () => ro.disconnect();
  }, [deck.width, deck.height]);

  const slide = deck.slides[Math.min(slideIdx, deck.slides.length - 1)];
  // Scale PowerPoint pt sizes relative to the rendered slide width (standard 16:9 slide ~ 720pt wide).
  const ptScale = box.w > 0 ? box.w / (deck.width / 12700) : 0.75;

  return (
    <div ref={stageRef} class={styles.pptStage}>
      <div
        class={styles.slideFrame}
        style={{
          width: box.w > 0 ? `${box.w}px` : "100%",
          height: box.h > 0 ? `${box.h}px` : undefined,
          aspectRatio: box.w > 0 ? undefined : `${deck.width} / ${deck.height}`,
          background: slide.background ?? "#ffffff",
        }}
      >
        {slide.elements.map((el, i) => {
          const boxStyle = {
            left: `${(el.x / deck.width) * 100}%`,
            top: `${(el.y / deck.height) * 100}%`,
            width: `${(el.w / deck.width) * 100}%`,
            height: `${(el.h / deck.height) * 100}%`,
          };
          if (el.type === "image") {
            return <img key={i} src={el.src} alt={el.alt} class={styles.slideImage} style={boxStyle} />;
          }
          return (
            <div key={i} class={styles.slideTextBox} style={boxStyle}>
              {el.paragraphs.map((p, pi) => (
                <p
                  key={pi}
                  style={{
                    textAlign: p.align as "left" | "center" | "right" | undefined,
                    fontWeight: p.bold ? 700 : undefined,
                    fontStyle: p.italic ? "italic" : undefined,
                    color: p.color ?? "#181a24",
                    fontSize: `${Math.max(8, Math.round((p.fontSizePt ?? 16) * ptScale))}px`,
                  }}
                >
                  {p.bullet ? "• " : ""}{p.text}
                </p>
              ))}
            </div>
          );
        })}
      </div>
    </div>
  );
}

export function OfficePreview({ url, name, fallbackText, header }: Props) {
  const ext = name.split(".").pop()?.toLowerCase() ?? "";
  const [state, setState] = useState<State>({ kind: "loading" });
  const [sheetIdx, setSheetIdx] = useState(0);
  const [slideIdx, setSlideIdx] = useState(0);
  const [showNotes, setShowNotes] = useState(false);

  useEffect(() => {
    let cancelled = false;
    let mediaUrls: string[] = [];

    setState({ kind: "loading" });
    setSheetIdx(0);
    setSlideIdx(0);
    setShowNotes(false);

    if (ext !== "xlsx" && ext !== "docx" && ext !== "pptx") {
      setState({ kind: "fallback" });
      return;
    }

    (async () => {
      try {
        const res = await fetch(url);
        if (!res.ok) throw new Error(`HTTP ${res.status}`);
        const buf = new Uint8Array(await res.arrayBuffer());
        if (cancelled) return;
        const zip = parseZip(buf);

        if (ext === "xlsx") {
          const sheets = await parseXlsx(zip);
          if (cancelled) return;
          setState(sheets.length ? { kind: "xlsx", sheets } : { kind: "fallback" });
        } else if (ext === "docx") {
          const doc = await parseDocx(zip);
          mediaUrls = doc.mediaUrls;
          if (cancelled) {
            mediaUrls.forEach((u) => URL.revokeObjectURL(u));
            return;
          }
          setState(doc.blocks.length ? { kind: "docx", doc } : { kind: "fallback" });
        } else {
          const deck = await parsePptx(zip);
          mediaUrls = deck.mediaUrls;
          if (cancelled) {
            mediaUrls.forEach((u) => URL.revokeObjectURL(u));
            return;
          }
          setState(deck.slides.length ? { kind: "pptx", deck } : { kind: "fallback" });
        }
      } catch (e) {
        if (!cancelled) setState({ kind: "fallback", reason: (e as Error).message });
      }
    })();

    return () => {
      cancelled = true;
      mediaUrls.forEach((u) => URL.revokeObjectURL(u));
    };
  }, [url, ext]);

  if (state.kind === "loading") {
    return (
      <PreviewShell header={header}>
        <div class={styles.center}>Parsing {ext.toUpperCase()}…</div>
      </PreviewShell>
    );
  }

  if (state.kind === "fallback") {
    return (
      <PreviewShell header={header} metaExtra={["text preview"]}>
        <div class={styles.codeWrap}>
          <div class={styles.codeScroll}>
            <pre class={styles.plainText}>{fallbackText || "(no extractable text)"}</pre>
          </div>
          {state.reason && <div class={styles.notice}>Rich preview unavailable ({state.reason}). Showing extracted text.</div>}
        </div>
      </PreviewShell>
    );
  }

  if (state.kind === "xlsx") {
    const sheet = state.sheets[Math.min(sheetIdx, state.sheets.length - 1)];
    const cols = Math.max(1, sheet.colCount);
    return (
      <PreviewShell header={header} metaExtra={[`${sheet.totalRows}×${sheet.colCount}`]} compactMeta>
        <div class={styles.codeWrap}>
          <div class={styles.sheetGridWrap}>
            <table class={styles.sheetTable}>
              <thead>
                <tr>
                  <th class={styles.sheetRowHdr}>#</th>
                  {Array.from({ length: cols }, (_, c) => <th key={c}>{colLetter(c)}</th>)}
                </tr>
              </thead>
              <tbody>
                {sheet.rows.map((row, r) => (
                  <tr key={r}>
                    <td class={styles.sheetRowHdr}>{r + 1}</td>
                    {Array.from({ length: cols }, (_, c) => (
                      <td key={c} title={row[c] ?? ""}>{row[c] ?? ""}</td>
                    ))}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          {sheet.truncated && (
            <div class={styles.notice}>Preview capped at 500 rows × 60 columns. Press Enter to open full workbook.</div>
          )}
          {state.sheets.length > 1 && (
            <div class={styles.sheetTabs} role="tablist" aria-label="Worksheets">
              {state.sheets.map((s, i) => (
                <button
                  key={s.name + i}
                  type="button"
                  role="tab"
                  class={styles.sheetTab}
                  aria-selected={i === sheetIdx}
                  onClick={() => setSheetIdx(i)}
                >
                  {s.name}
                </button>
              ))}
            </div>
          )}
        </div>
      </PreviewShell>
    );
  }

  if (state.kind === "docx") {
    return (
      <PreviewShell header={header}>
        <div class={styles.docScroll}>
          <article class={styles.docPage}>{renderDocxBlocks(state.doc.blocks)}</article>
        </div>
      </PreviewShell>
    );
  }

  const { deck } = state;
  const slide = deck.slides[Math.min(slideIdx, deck.slides.length - 1)];
  const multi = deck.slides.length > 1;
  const controls = (multi || slide.notes) ? (
    <>
      {multi && (
        <div class={styles.inlineGroup}>
          <button
            type="button"
            class={styles.iconToolBtn}
            disabled={slideIdx <= 0}
            aria-label="Previous slide"
            onClick={() => setSlideIdx((n) => Math.max(0, n - 1))}
          >
            <ChevronLeft size={13} />
          </button>
          <span class={styles.meta}>{slideIdx + 1} / {deck.slides.length}</span>
          <button
            type="button"
            class={styles.iconToolBtn}
            disabled={slideIdx >= deck.slides.length - 1}
            aria-label="Next slide"
            onClick={() => setSlideIdx((n) => Math.min(deck.slides.length - 1, n + 1))}
          >
            <ChevronRight size={13} />
          </button>
        </div>
      )}
      {slide.notes && (
        <button
          type="button"
          class={styles.toolBtn}
          aria-pressed={showNotes}
          onClick={() => setShowNotes((v) => !v)}
        >
          Notes
        </button>
      )}
    </>
  ) : undefined;

  return (
    <PreviewShell
      header={header}
      metaExtra={multi ? undefined : ["1 slide"]}
      controls={controls}
      compactMeta={multi}
    >
      <div class={styles.pptWrap}>
        <SlideStage deck={deck} slideIdx={slideIdx} />
        {showNotes && slide.notes && <div class={styles.slideNotes}>{slide.notes}</div>}
      </div>
    </PreviewShell>
  );
}
