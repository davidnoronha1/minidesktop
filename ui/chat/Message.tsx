import DOMPurify from "dompurify";
import hljs from "highlight.js";
import "highlight.js/styles/github-dark.css";
import "katex/dist/katex.min.css";
import { Renderer, type Tokens } from "marked";
import mermaid from "mermaid";
import { useEffect, useMemo, useRef } from "preact/hooks";
import type { ChatMessage } from "../../chat/src/app";
import { copyText } from "../../md-shared/ui/clipboard";
import { escapeHtml } from "../format";
import { createMarkdownRenderer } from "../markdown";
import styles from "./chat.module.css";

// Protect code before Marked can consume the escapes in LaTeX delimiters.
// Match the opening fence length, including unfinished fences during streaming.
export function normalizeMath(markdown: string): string {
  const fence = /^ {0,3}(?:(`{3,})[^`\n]*|(~{3,})[^\n]*)\n[\s\S]*?(?:^ {0,3}\1\2[`~]*[ \t]*\r?$|(?![\s\S]))/;
  const span = /(?<!`)(?<ticks>`+)(?!`)[\s\S]*?(?<!`)\k<ticks>(?!`)/;
  const code = new RegExp(fence.source + "|" + span.source, "gm");
  function normalize(text: string) {
    return text.replace(/\\\\|\\\[([\s\S]*?)\\\]|\\\((.*?)\\\)/g, (raw, display, inline) => {
      if (display !== undefined) return "\n$$\n" + display.trim() + "\n$$\n";
      if (inline !== undefined) return "$" + inline.trim() + "$";
      return raw;
    });
  }

  let result = "";
  let offset = 0;
  for (const match of markdown.matchAll(code)) {
    result += normalize(markdown.slice(offset, match.index)) + match[0];
    offset = match.index + match[0].length;
  }
  return result + normalize(markdown.slice(offset));
}

let mermaidSeq = 0;
const palette = getComputedStyle(document.documentElement);
const color = (name: string) => palette.getPropertyValue("--md-" + name).trim();
mermaid.initialize({
  startOnLoad: false,
  suppressErrorRendering: true,
  securityLevel: "strict",
  theme: "dark",
  htmlLabels: false,
  themeVariables: {
    background: color("panel"),
    primaryColor: color("selected"),
    primaryTextColor: color("text"),
    primaryBorderColor: color("accent"),
    lineColor: color("muted"),
    fontFamily: palette.getPropertyValue("--md-font").trim(),
  },
});

const renderMarkdown = createMarkdownRenderer({
  breaks: true,
  blockMathClass: styles.mathBlock,
  inlineDisplayMath: true,
  renderer: {
    html: ({ text }) => {
      if (/^\s*<svg[\s>]/i.test(text)) {
        return `<div class="${styles.mermaid}">${DOMPurify.sanitize(text, {
          USE_PROFILES: { svg: true, svgFilters: true },
          FORBID_TAGS: ["script", "foreignObject"],
        })}</div>`;
      }
      return escapeHtml(text);
    },
    image: ({ href, title, text }) => {
      const safe = href && /^(https?:|data:image\/)/i.test(href.trim());
      if (!safe) return escapeHtml(text);
      const t = title ? ` title="${escapeHtml(title)}"` : "";
      return `<img src="${escapeHtml(href.trim())}" alt="${escapeHtml(text)}"${t} />`;
    },
    table(token) {
      return `<div class="${styles.tableWrap}">${Renderer.prototype.table.call(this, token)}</div>`;
    },
    code({ text, lang }: Tokens.Code) {
      const language = lang?.trim().split(/\s+/)[0] || "text";
      if (language === "svg") {
        const clean = DOMPurify.sanitize(text, {
          USE_PROFILES: { svg: true, svgFilters: true },
          FORBID_TAGS: ["script", "foreignObject"],
        });
        if (clean.trim()) return `<div class="${styles.mermaid}">${clean}</div>`;
      }
      const diagram = language === "mermaid";
      const highlighted = hljs.getLanguage(language)
        ? hljs.highlight(text, { language }).value
        : escapeHtml(text);
      return `<div class="${styles.codeBlock}"${diagram ? ' data-mermaid' : ''}>
        <div class="${styles.codeBar}"><span>${escapeHtml(language)}</span><button type="button">Copy</button></div>
        <pre><code class="hljs">${highlighted}</code></pre></div>`;
    },
  },
});

async function copyCode(button: HTMLButtonElement) {
  const pre = button.parentElement?.nextElementSibling;
  if (!pre || button.disabled) return;
  button.disabled = true;
  button.textContent = (await copyText(pre.textContent ?? "")) ? "Copied" : "Copy failed";
  setTimeout(() => {
    button.textContent = "Copy";
    button.disabled = false;
  }, 1600);
}

export function Message({ msg, streaming }: { msg: ChatMessage; streaming: boolean }) {
  const ref = useRef<HTMLDivElement>(null);
  const html = useMemo(() => (msg.role === "assistant" ? renderMarkdown(normalizeMath(msg.text)) : ""), [msg.role, msg.text]);

  useEffect(() => {
    if (!ref.current || streaming) return;
    let cancelled = false;
    ref.current.querySelectorAll<HTMLElement>("[data-mermaid]").forEach(async (node) => {
      const code = node.querySelector("code")?.textContent;
      if (!code) return;
      try {
        const { svg } = await mermaid.render(`md-mermaid-${++mermaidSeq}`, code);
        if (cancelled) return;
        node.innerHTML = DOMPurify.sanitize(svg, { USE_PROFILES: { svg: true, svgFilters: true } });
        node.className = styles.mermaid;
      } catch {
        // Leave the copyable source in place for invalid diagrams.
      }
    });
    return () => { cancelled = true; };
  }, [html, streaming]);

  if (msg.role === "user") return <div class={styles.user}>{msg.text}</div>;
  if (msg.role === "error") return <div class={styles.error}>{msg.text}</div>;
  return (
    <div
      ref={ref}
      class={streaming ? `${styles.assistant} ${styles.streaming}` : styles.assistant}
      onClick={({ target }) => {
        if (target instanceof HTMLButtonElement) void copyCode(target);
      }}
      dangerouslySetInnerHTML={{ __html: html }}
    />
  );
}
