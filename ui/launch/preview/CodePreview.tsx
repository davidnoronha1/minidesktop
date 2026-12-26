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

  const lines = useMemo(() => {
    if (kind === "binary" || kind === "archive" || !resolvedLang) {
      return text.split(/\r?\n/);
    }
    try {
      const html = hljs.highlight(text, { language: resolvedLang }).value;
      return html.split(/\r?\n/);
    } catch {
      return text.split(/\r?\n/).map(escapeHtml);
    }
  }, [text, resolvedLang, kind]);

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
    `${lines.length} ${lines.length === 1 ? "line" : "lines"}`,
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
            <table class={styles.codeTable}>
              <tbody>
                {lines.map((line, i) => (
                  <tr key={i}>
                    <td class={styles.lineNum}>{i + 1}</td>
                    {resolvedLang
                      ? <td class={styles.codeLine} dangerouslySetInnerHTML={{ __html: line || " " }} />
                      : <td class={styles.codeLine}>{line || " "}</td>}
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        </div>
        {truncated && (
          <div class={styles.notice}>Showing first 256 KB of file. Press Enter to open full file.</div>
        )}
      </div>
    </PreviewShell>
  );
}
