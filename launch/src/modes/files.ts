// Fuzzy file search over the user's home directory via aerogel's built-in `fs_search`.
// Trigger explicitly with `@fs <query>`, or automatically for paths and extensions.

import fuzzysort from "fuzzysort";
import { fileKindIcon, modeIcons } from "../../../ui/launch/ModeIcons";
import type { FileMatch } from "../host";
import { defineMode, type Item, score } from "../mode";

const LIMIT = 30;
const SEARCH_DEBOUNCE_MS = 120;
const LOOKS_LIKE_PATH = /(^~)|\/|(\.[a-z0-9]{1,8}$)/i;

function waitForIdle(ms: number, signal: AbortSignal): Promise<boolean> {
  if (signal.aborted) return Promise.resolve(false);
  return new Promise((resolve) => {
    const onAbort = () => {
      clearTimeout(timer);
      resolve(false);
    };
    const timer = setTimeout(() => {
      signal.removeEventListener("abort", onAbort);
      resolve(true);
    }, ms);
    signal.addEventListener("abort", onAbort, { once: true });
  });
}

function compactPath(path: string): string {
  const m = /^\/home\/[^/]+(\/.*)?$/.exec(path);
  return m ? `~${m[1] ?? ""}` : path;
}

export function rankFiles(matches: FileMatch[], query: string): { file: FileMatch; quality: number }[] {
  const q = query.trim();
  if (!q) return matches.slice(0, LIMIT).map((file) => ({ file, quality: 0.6 }));
  const ranked = fuzzysort.go(q, matches, {
    keys: ["name", "path"],
    limit: LIMIT,
    threshold: 0.01,
    scoreFn: ([name, path]) => Math.max(name.score, 0.75 * path.score),
  });
  return ranked.map((r) => ({ file: r.obj, quality: r.score }));
}

export const files = defineMode({
  id: "files",
  name: "Files",
  icon: modeIcons.files,
  prefix: "@fs ",
  needs: ["fs_search", "files.open"],
  claim: (input) => {
    const q = input.trim();
    return q && LOOKS_LIKE_PATH.test(q) ? { query: q } : null;
  },
  async results(query, { host, signal }) {
    const q = query.trim();
    if (q && !(await waitForIdle(SEARCH_DEBOUNCE_MS, signal))) return [];
    const res = await host("fs_search", { query: q, limit: 80, maxDepth: 5 });
    if (signal.aborted) return [];
    return rankFiles(res.matches ?? [], query).map(({ file, quality }): Item => ({
      id: file.path,
      title: file.name,
      subtitle: compactPath(file.path),
      icon: fileKindIcon(file.kind, file.name),
      meta: {
        kind: "file",
        path: file.path,
        name: file.name,
        fileKind: file.kind,
        mime: file.mime,
        language: file.language,
        size: file.size,
        mtimeMs: file.mtimeMs,
      },
      score: score.match(quality),
      actions: [
        { label: "Open", run: () => host("files.open", { path: file.path }) },
        {
          label: "Copy path",
          run: async () => {
            try {
              await navigator.clipboard.writeText(file.path);
            } catch {
              const area = document.createElement("textarea");
              area.value = file.path;
              area.style.position = "fixed";
              area.style.opacity = "0";
              document.body.appendChild(area);
              area.select();
              document.execCommand("copy");
              area.remove();
            }
          },
        },
      ],
    }));
  },
});
