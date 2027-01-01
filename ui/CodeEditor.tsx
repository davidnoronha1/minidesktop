import "highlight.js/styles/github-dark.css";
import { cx } from "@aerogel/ui";
import { useMemo } from "preact/hooks";
import styles from "./CodeEditor.module.css";

const INDENT = "  ";

interface CodeEditorProps {
  id?: string;
  label: string;
  value: string;
  /** Returns highlight.js markup. The app picks the languages, as all of them are about 1 MB. */
  highlight: (code: string) => string;
  /** The line with a mistake, from 1. */
  wrong?: number | null;
  onChange: (value: string) => void;
}

/** Colored as md-launch's code previews are: a textarea without a color of its own, over the same text highlighted. */
export function CodeEditor({ id, label, value, highlight, wrong, onChange }: CodeEditorProps) {
  const html = useMemo(() => highlight(value), [value, highlight]);
  const lines = value.split("\n").length;

  function onKeyDown(event: KeyboardEvent & { currentTarget: HTMLTextAreaElement }) {
    if (event.ctrlKey || event.altKey || event.metaKey || event.isComposing) return;
    const { selectionStart: at, selectionEnd: end } = event.currentTarget;
    let text: string;
    if (event.key === "Tab" && !event.shiftKey) text = INDENT;
    else if (event.key === "Enter") {
      const line = value.slice(value.lastIndexOf("\n", at - 1) + 1, at);
      text = `\n${/^[ \t]*/.exec(line)![0]}${at === end && /\{\s*$/.test(line) ? INDENT : ""}`;
    } else return;
    event.preventDefault();
    // Unlike setting the value, this can be undone with Ctrl+Z.
    document.execCommand("insertText", false, text);
  }

  return (
    <div className={styles.editor}>
      <div className={styles.lines} aria-hidden="true">
        {Array.from({ length: lines }, (_, i) => <div key={i} data-wrong={i + 1 === wrong || undefined}>{i + 1}</div>)}
      </div>
      <div className={styles.code}>
        {wrong && wrong <= lines && <div className={styles.wrong} style={{ "--line": wrong - 1 }} />}
        {/* The last line needs something in it to have a height. */}
        <pre className={cx("hljs", styles.colors)} aria-hidden="true" dangerouslySetInnerHTML={{ __html: `${html}\n` }} />
        <textarea id={id} aria-label={label} value={value} spellcheck={false} autocomplete="off" wrap="off"
          onKeyDown={onKeyDown} onInput={(event) => onChange(event.currentTarget.value)} />
      </div>
    </div>
  );
}
