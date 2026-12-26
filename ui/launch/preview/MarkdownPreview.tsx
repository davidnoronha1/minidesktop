import "highlight.js/styles/github-dark.css";
import "katex/dist/katex.min.css";
import { type Tokens } from "marked";
import { useEffect, useMemo, useRef, useState } from "preact/hooks";
import hljs from "./hljs";
import type { Host } from "../../../launch/src/host";
import { escapeHtml, fileUrlOf } from "../../format";
import { createMarkdownRenderer } from "../../markdown";
import { resolveLocalImagePath } from "./markdownPaths";
import styles from "./preview.module.css";

export { resolveLocalImagePath };

interface Props {
  text: string;
  size: number;
  filePath: string;
  host: Host;
}

function rewriteLocalImgAttrs(html: string): string {
  return html.replace(/<img\b([^>]*?)\bsrc=(["'])([^"']+)\2([^>]*)>/gi, (whole, pre, q, src, post) => {
    const trimmed = src.trim();
    if (/^(https?:|data:|blob:)/i.test(trimmed)) return whole;
    return `<img${pre}data-local-src=${q}${escapeHtml(trimmed)}${q}${post}>`;
  });
}

const renderMarkdown = createMarkdownRenderer({
  addAttr: ["data-local-src"],
  renderer: {
    html: ({ text }) => rewriteLocalImgAttrs(text),
    image: ({ href, title, text }) => {
      const trimmed = href?.trim() ?? "";
      if (!trimmed) return escapeHtml(text);
      const t = title ? ` title="${escapeHtml(title)}"` : "";
      if (/^(https?:|data:image\/)/i.test(trimmed)) {
        return `<img src="${escapeHtml(trimmed)}" alt="${escapeHtml(text)}"${t} />`;
      }
      if (/^[a-z][a-z0-9+.-]*:/i.test(trimmed) && !/^file:/i.test(trimmed)) {
        return escapeHtml(text);
      }
      return `<img data-local-src="${escapeHtml(trimmed)}" alt="${escapeHtml(text)}"${t} />`;
    },
    code({ text, lang }: Tokens.Code) {
      const language = lang?.trim().split(/\s+/)[0] || "";
      const highlighted = language && hljs.getLanguage(language)
        ? hljs.highlight(text, { language }).value
        : escapeHtml(text);
      return `<pre><code class="hljs">${highlighted}</code></pre>`;
    },
  },
});

export function MarkdownPreview({ text, size, filePath, host }: Props) {
  const [source, setSource] = useState(false);
  const bodyRef = useRef<HTMLElement>(null);

  const html = useMemo(() => (source ? "" : renderMarkdown(text)), [text, source]);

  // Grant and bind local images relative to the markdown document, revoking tokens on change/unmount.
  useEffect(() => {
    const root = bodyRef.current;
    if (!root || source) return;
    let cancelled = false;
    const tokens: string[] = [];
    const grantedByPath = new Map<string, Promise<string | null>>();

    const grant = (absPath: string): Promise<string | null> => {
      const existing = grantedByPath.get(absPath);
      if (existing) return existing;
      const promise = host("fs_open", { path: absPath })
        .then((res) => {
          if (cancelled) {
            if (res.token) void host("fs_revoke", { token: res.token }).catch(() => {});
            return null;
          }
          tokens.push(res.token);
          return fileUrlOf(res.token);
        })
        .catch(() => null);
      grantedByPath.set(absPath, promise);
      return promise;
    };

    const imgs = root.querySelectorAll<HTMLImageElement>("img[data-local-src]");
    imgs.forEach((img) => {
      const raw = img.getAttribute("data-local-src") ?? "";
      const absPath = resolveLocalImagePath(raw, filePath);
      if (!absPath) {
        img.alt = img.alt || raw;
        return;
      }
      void grant(absPath).then((url) => {
        if (cancelled) return;
        if (url) {
          img.src = url;
          img.removeAttribute("data-local-src");
        } else {
          img.setAttribute("data-missing", "true");
        }
      });
    });

    return () => {
      cancelled = true;
      for (const token of tokens) {
        void host("fs_revoke", { token }).catch(() => {});
      }
    };
  }, [html, filePath, source, host]);

  return (
    <div class={styles.codeWrap}>
      <div class={styles.subBar}>
        <span>Markdown</span>
        <div class={styles.subBarRight}>
          <button
            type="button"
            class={styles.toolBtn}
            aria-pressed={!source}
            onClick={() => setSource(false)}
          >
            Preview
          </button>
          <button
            type="button"
            class={styles.toolBtn}
            aria-pressed={source}
            onClick={() => setSource(true)}
          >
            Source
          </button>
        </div>
      </div>
      <div class={styles.codeScroll}>
        {source
          ? <pre class={styles.plainText}>{text}</pre>
          : <article ref={bodyRef} class={styles.mdBody} dangerouslySetInnerHTML={{ __html: html }} />}
      </div>
      {size > 256 * 1024 && (
        <div class={styles.notice}>Showing first 256 KB of document. Press Enter to open full file.</div>
      )}
    </div>
  );
}
