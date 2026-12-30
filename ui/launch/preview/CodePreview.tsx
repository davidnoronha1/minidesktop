import "highlight.js/styles/github-dark.css";
import { useMemo, useState } from "preact/hooks";
import { copyText } from "../../../md-shared/ui/clipboard";
import { escapeHtml } from "../../format";
import hljs from "./hljs";
import { type PreviewHeaderInfo, PreviewShell } from "./PreviewHeader";
import styles from "./preview.module.css";

interface Props {
  text: string;
  language: string;
  size: number;
  kind: string;
  mime?: string;
  header: PreviewHeaderInfo;
}

const HIGHLIGHT_LIMIT = 48 * 1024;

function parseCsvRows(text: string, delimiter: string): string[][] {
  const rows: string[][] = [];
  const lines = text.split(/\r?\n/).slice(0, 200);
  for (const line of lines) {
    if (!line.length) continue;
    const cells: string[] = [];
    let cur = "";
    let inQuotes = false;
    for (let i = 0; i < line.length; i++) {
      const ch = line[i];
      if (ch === '"') {
        if (inQuotes && line[i + 1] === '"') {
          cur += '"';
          i++;
        } else {
          inQuotes = !inQuotes;
        }
      } else if (ch === delimiter && !inQuotes) {
        cells.push(cur);
        cur = "";
      } else {
        cur += ch;
      }
    }
    cells.push(cur);
    rows.push(cells);
  }
  return rows;
}

export function CodePreview({ text, language, size, kind, mime, header }: Props) {
  const [copied, setCopied] = useState(false);
  const [rawView, setRawView] = useState(false);
  const tableDelim = mime === "text/csv" ? "," : mime === "text/tab-separated-values" ? "\t" : null;
  const resolvedLang = useMemo(() => {
    if (language && language !== "plaintext" && hljs.getLanguage(language)) return language;
    return "";
  }, [language]);

  // One <pre> of markup instead of a table row per line: thousands of rows made big files slow.
  // highlight.js only runs on the start of the file, since a preview is mostly a glance; the rest
  // is shown plain. A whole-file pass over 256 KB takes long enough to stall the launcher.
  const { html, lineCount } = useMemo(() => {
    const count = text ? text.split("\n").length : 1;
    if (kind === "binary" || kind === "archive") return { html: "", lineCount: count };
    if (!resolvedLang) return { html: escapeHtml(text), lineCount: count };
    let cut = text.length;
    if (cut > HIGHLIGHT_LIMIT) {
      const nl = text.indexOf("\n", HIGHLIGHT_LIMIT);
      cut = nl < 0 ? text.length : nl;
    }
    try {
      const head = hljs.highlight(text.slice(0, cut), { language: resolvedLang, ignoreIllegals: true }).value;
      return { html: head + escapeHtml(text.slice(cut)), lineCount: count };
    } catch {
      return { html: escapeHtml(text), lineCount: count };
    }
  }, [text, resolvedLang, kind]);

  const gutter = useMemo(() => {
    let out = "1";
    for (let i = 2; i <= lineCount; i++) out += "\n" + i;
    return out;
  }, [lineCount]);

  const truncated = size > 256 * 1024 && (kind === "code" || kind === "text");

  const csvRows = useMemo(() => {
    if (!tableDelim || rawView) return null;
    return parseCsvRows(text, tableDelim);
  }, [text, tableDelim, rawView]);

  async function copyAll() {
    await copyText(text);
    setCopied(true);
    setTimeout(() => setCopied(false), 1400);
  }

  const label = tableDelim
    ? (tableDelim === "\t" ? "TSV" : "CSV")
    : (resolvedLang || (kind === "archive" ? "archive" : kind === "binary" ? "hex" : "text"));

  const metaExtra = [
    label,
    `${lineCount} ${lineCount === 1 ? "line" : "lines"}`,
  ];

  const controls = (
    <>
      {tableDelim && (
        <div class={styles.segmented}>
          <button type="button" class={styles.segBtn} aria-pressed={!rawView} onClick={() => setRawView(false)}>Table</button>
          <button type="button" class={styles.segBtn} aria-pressed={rawView} onClick={() => setRawView(true)}>Raw</button>
        </div>
      )}
      <button type="button" class={styles.toolBtn} onClick={() => void copyAll()}>
        {copied ? "Copied" : "Copy"}
      </button>
    </>
  );

  return (
    <PreviewShell header={header} metaExtra={metaExtra} controls={controls} showBadge={false} compactMeta>
      <div class={styles.codeWrap}>
        <div class={styles.codeScroll}>
          {csvRows && csvRows.length > 0 ? (
            <table class={styles.sheetTable}>
              <thead>
                <tr>
                  <th class={styles.sheetRowHdr}>#</th>
                  {csvRows[0].map((col, i) => <th key={i}>{col || `Col ${i + 1}`}</th>)}
                </tr>
              </thead>
              <tbody>
                {csvRows.slice(1).map((row, r) => (
                  <tr key={r}>
                    <td class={styles.sheetRowHdr}>{r + 1}</td>
                    {row.map((cell, c) => <td key={c} title={cell}>{cell}</td>)}
                  </tr>
                ))}
              </tbody>
            </table>
          ) : kind === "binary" || kind === "archive" ? (
            <pre class={styles.plainText}>{text || "(empty)"}</pre>
          ) : (
            <div class={styles.codeTable}>
              <pre class={styles.lineNum} aria-hidden="true">{gutter}</pre>
              <pre class={`${styles.codeLine} hljs`} dangerouslySetInnerHTML={{ __html: html || " " }} />
            </div>
          )}
        </div>
        {truncated && (
          <div class={styles.notice}>Showing first 256 KB of file. Press Enter to open full file.</div>
        )}
      </div>
    </PreviewShell>
  );
}
