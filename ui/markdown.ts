import DOMPurify from "dompurify";
import katex from "katex";
import { Marked, type RendererObject, type Tokens } from "marked";

export interface MarkdownOptions {
  breaks?: boolean;
  blockMathClass?: string;
  inlineDisplayMath?: boolean;
  addAttr?: string[];
  renderer: RendererObject;
}

export function createMarkdownRenderer(opts: MarkdownOptions) {
  const math = (tex: string, displayMode: boolean) => {
    const html = katex.renderToString(tex.trim(), {
      displayMode,
      output: "htmlAndMathml",
      throwOnError: false,
      trust: false,
    });
    return displayMode && opts.blockMathClass
      ? `<span class="${opts.blockMathClass}">${html}</span>`
      : html;
  };

  const md = new Marked({
    gfm: true,
    breaks: opts.breaks ?? false,
    renderer: opts.renderer,
    extensions: [
      {
        name: "blockMath",
        level: "block",
        start(src) {
          const idx = src.search(/\n {0,3}\$\$/);
          return idx < 0 ? -1 : idx + 1;
        },
        tokenizer(src) {
          const m = /^ {0,3}\$\$((?:(?!\$\$)[\s\S])+)\$\$[ \t]*(?:\n|$)/.exec(src);
          if (m) return { type: "blockMath", raw: m[0], text: m[1] };
        },
        renderer: (token) => math((token as Tokens.Generic).text, true),
      },
      {
        name: "inlineMath",
        level: "inline",
        start: (src) => src.indexOf("$"),
        tokenizer(src) {
          if (opts.inlineDisplayMath) {
            const display = /^\$\$([\s\S]+?)\$\$/.exec(src);
            if (display) return { type: "inlineMath", raw: display[0], text: display[1], display: true };
          }
          const m = /^\$(?![\s$])((?:\\[^\n]|[^$\\\n])+?)(?<!\s)\$(?!\d)/.exec(src);
          if (m) return { type: "inlineMath", raw: m[0], text: m[1] };
        },
        renderer: (token) => math((token as Tokens.Generic).text, !!(token as Tokens.Generic).display),
      },
    ],
  });

  return (src: string) =>
    DOMPurify.sanitize(md.parse(src, { async: false }), {
      USE_PROFILES: { html: true, svg: true, mathMl: true },
      ADD_TAGS: ["semantics", "annotation"],
      ...(opts.addAttr ? { ADD_ATTR: opts.addAttr } : {}),
    });
}
