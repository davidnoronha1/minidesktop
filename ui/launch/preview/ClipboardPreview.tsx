import { useCallback, useEffect, useState } from "preact/hooks";
import type { Host } from "../../../launch/src/host";
import { parseClipboardPaths } from "../../../launch/src/modes/clipboard";
import { FilePreview, inferKindFromName } from "./FilePreview";
import styles from "./preview.module.css";

function baseName(path: string): string {
  const slash = path.lastIndexOf("/");
  return slash >= 0 ? path.slice(slash + 1) || path : path;
}

export function ClipboardPreview({ id, mime, host }: { id: string; mime?: string; host: Host }) {
  const [content, setContent] = useState<string>();
  const [parsed, setParsed] = useState<{ paths: string[]; isUri: boolean } | null>(null);
  const [activeFile, setActiveFile] = useState(0);
  const [failed, setFailed] = useState(false);

  useEffect(() => {
    let cancelled = false;
    setContent(undefined);
    setParsed(null);
    setActiveFile(0);
    setFailed(false);
    void host("clipboard.preview", { id }).then((encoded) => {
      if (cancelled) return;
      if (mime) {
        setContent(`data:${mime};base64,${encoded}`);
      } else {
        const text = new TextDecoder().decode(Uint8Array.from(atob(encoded), (byte) => byte.charCodeAt(0)));
        setParsed(parseClipboardPaths(text));
        setContent(text);
      }
    }).catch(() => {
      if (!cancelled) setFailed(true);
    });
    return () => { cancelled = true; };
  }, [host, id, mime]);

  const fallbackToText = useCallback(() => setParsed(null), []);

  if (parsed?.paths.length) {
    const idx = Math.min(activeFile, parsed.paths.length - 1);
    const path = parsed.paths[idx];
    const name = baseName(path);
    const preview = (
      <FilePreview
        meta={{
          kind: "file",
          path,
          name,
          fileKind: inferKindFromName(name),
          mime: "",
          language: "",
          size: 0,
          mtimeMs: 0,
        }}
        host={host}
        immediate
        onOpen={() => void host("files.open", { path }).then(() => window.close()).catch(() => {})}
        onUnavailable={parsed.isUri ? undefined : fallbackToText}
      />
    );
    if (parsed.paths.length === 1) return preview;
    return (
      <section class={styles.pane} aria-label="Clipboard preview">
        <div class={styles.clipboardFiles}>
          {parsed.paths.map((p, i) => (
            <button
              key={p}
              type="button"
              class={styles.segBtn}
              aria-pressed={i === idx}
              onPointerDown={(e) => e.preventDefault()}
              onClick={() => setActiveFile(i)}
              title={p}
            >
              {baseName(p)}
            </button>
          ))}
        </div>
        <div class={styles.clipboardFileBody}>{preview}</div>
      </section>
    );
  }

  return (
    <section class={styles.pane} aria-label="Clipboard preview">
      <div class={styles.header}>Clipboard preview</div>
      {failed ? <div class={styles.clipboardStatus}>Preview unavailable</div>
        : content === undefined ? <div class={styles.clipboardStatus}>Loading preview…</div>
        : mime ? <img class={styles.clipboardImage} src={content} alt="Clipboard image" onError={() => setFailed(true)} />
        : <pre class={styles.clipboardText}>{content}</pre>}
    </section>
  );
}
