import { useEffect, useState } from "preact/hooks";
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
import styles from "./preview.module.css";

interface Props {
  url: string;
  name: string;
  fallbackText: string;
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

export function OfficePreview({ url, name, fallbackText }: Props) {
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
    return <div class={styles.center}>Parsing {ext.toUpperCase()}…</div>;
  }

  if (state.kind === "fallback") {
    return (
      <div class={styles.codeWrap}>
        <div class={styles.subBar}>
          <span>{ext.toUpperCase() || "Office"} text preview</span>
        </div>
        <div class={styles.codeScroll}>
          <pre class={styles.plainText}>{fallbackText || "(no extractable text)"}</pre>
        </div>
        {state.reason && <div class={styles.notice}>Rich preview unavailable ({state.reason}). Showing extracted text.</div>}
      </div>
    );
  }

  if (state.kind === "xlsx") {
    const sheet = state.sheets[Math.min(sheetIdx, state.sheets.length - 1)];
    const cols = Math.max(1, sheet.colCount);
    return (
      <div class={styles.codeWrap}>
        <div class={styles.subBar}>
          <span>{sheet.name}</span>
          <span>·</span>
          <span>{sheet.totalRows} rows × {sheet.colCount} cols</span>
        </div>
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
                class={styles.toolBtn}
                aria-selected={i === sheetIdx}
                aria-pressed={i === sheetIdx}
                onClick={() => setSheetIdx(i)}
              >
                {s.name}
              </button>
            ))}
          </div>
        )}
      </div>
    );
  }

  if (state.kind === "docx") {
    return (
      <div class={styles.docScroll}>
        <article class={styles.docPage}>{renderDocxBlocks(state.doc.blocks)}</article>
      </div>
    );
  }

  const { deck } = state;
  const slide = deck.slides[Math.min(slideIdx, deck.slides.length - 1)];
  const aspect = `${deck.width} / ${deck.height}`;
  return (
    <div class={styles.pptWrap}>
      <div class={styles.subBar}>
        <button
          type="button"
          class={styles.toolBtn}
          disabled={slideIdx <= 0}
          onClick={() => setSlideIdx((n) => Math.max(0, n - 1))}
        >
          Prev
        </button>
        <span>Slide {slideIdx + 1} / {deck.slides.length}</span>
        <button
          type="button"
          class={styles.toolBtn}
          disabled={slideIdx >= deck.slides.length - 1}
          onClick={() => setSlideIdx((n) => Math.min(deck.slides.length - 1, n + 1))}
        >
          Next
        </button>
        {slide.notes && (
          <div class={styles.subBarRight}>
            <button
              type="button"
              class={styles.toolBtn}
              aria-pressed={showNotes}
              onClick={() => setShowNotes((v) => !v)}
            >
              Notes
            </button>
          </div>
        )}
      </div>
      <div class={styles.pptStage}>
        <div
          class={styles.slideFrame}
          style={{ aspectRatio: aspect, background: slide.background ?? "#ffffff" }}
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
                      fontSize: p.fontSizePt ? `clamp(8px, ${(p.fontSizePt / 28) * 1.45}vw, 26px)` : "clamp(9px, 1vw, 15px)",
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
      {showNotes && slide.notes && <div class={styles.slideNotes}>{slide.notes}</div>}
    </div>
  );
}
