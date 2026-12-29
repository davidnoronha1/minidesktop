import { copyOrThrow } from "../../../md-shared/ui/clipboard";
// Fuzzy file & folder search over the user's home directory via aerogel's built-in `fs_search`.
// Trigger explicitly with `@fs <query>`, or automatically for paths and extensions.

import fuzzysort from "fuzzysort";
import { createElement, type ComponentChildren } from "preact";
import { FileIcon, modeIcons } from "../../../ui/launch/ModeIcons";
import type { FileMatch } from "../host";
import { defineMode, type Item, score } from "../mode";

const LIMIT = 30;
const SEARCH_DEBOUNCE_MS = 120;
const LOOKS_LIKE_PATH = /(^~)|\/|(\.[a-z0-9]{1,8}$)/i;
const LOOKS_LIKE_FOLDER_WORD = /^[^\s+\-*/^%!()=@]{2,}$/;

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

export function compactDir(path: string): string {
  const slash = path.lastIndexOf("/");
  if (slash <= 0) return "/";
  return compactPath(path.slice(0, slash));
}

/** True only for non-exact, non-contiguous fuzzy matches (e.g. "rtr" in "router.ts"). */
export function isFuzzyMatch(target: string, query: string, indexes: readonly number[]): boolean {
  const q = query.trim();
  if (!q || indexes.length === 0) return false;
  if (target.toLowerCase() === q.toLowerCase()) return false;
  for (let i = 1; i < indexes.length; i++) {
    if (indexes[i] !== indexes[i - 1] + 1) return true;
  }
  return false;
}

/** Maps fuzzysort character indexes from the full path onto its shortened parent directory string. */
export function mapPathIndexesToCompactDir(
  fullPath: string,
  dirStr: string,
  rawIndexes: readonly number[],
): number[] {
  if (!rawIndexes.length) return [];
  const slash = fullPath.lastIndexOf("/");
  if (slash <= 0) return [];
  const homeMatch = /^\/home\/[^/]+/.exec(fullPath);
  const shift = homeMatch && dirStr.startsWith("~") ? homeMatch[0].length - 1 : 0;
  const out: number[] = [];
  for (const idx of rawIndexes) {
    if (idx >= slash) continue;
    const mapped = idx - shift;
    if (mapped >= 0 && mapped < dirStr.length) out.push(mapped);
  }
  return out;
}

/** Wraps contiguous runs of matched character indexes in `<mark>` elements. */
export function highlightText(text: string, indexes: readonly number[]): ComponentChildren {
  if (!indexes.length) return text;
  const parts: ComponentChildren[] = [];
  let cursor = 0;
  let i = 0;
  while (i < indexes.length) {
    const start = indexes[i];
    if (start < cursor || start >= text.length) {
      i++;
      continue;
    }
    let end = start + 1;
    while (i + 1 < indexes.length && indexes[i + 1] === end) {
      end++;
      i++;
    }
    if (start > cursor) parts.push(text.slice(cursor, start));
    parts.push(createElement("mark", { class: "md-match" }, text.slice(start, end)));
    cursor = end;
    i++;
  }
  if (cursor < text.length) parts.push(text.slice(cursor));
  return parts;
}

export interface RankedFile {
  file: FileMatch;
  quality: number;
  nameIndexes: number[];
  dirIndexes: number[];
}

export function rankFiles(matches: FileMatch[], query: string, dirsOnly = false): RankedFile[] {
  const q = query.trim();
  const pool = dirsOnly ? matches.filter((m) => m.kind === "directory") : matches;
  if (!q) {
    return pool.slice(0, LIMIT).map((file) => ({
      file,
      quality: 0.6,
      nameIndexes: [],
      dirIndexes: [],
    }));
  }
  if (dirsOnly) {
    const rankedDirs = fuzzysort.go(q, pool, {
      keys: ["name"],
      limit: LIMIT,
      threshold: 0.5,
      scoreFn: ([name]) => name.score,
    });
    return rankedDirs.map((r) => {
      const nameMatch = r[0];
      const nameFuzzy = nameMatch.score > 0 && isFuzzyMatch(r.obj.name, q, nameMatch.indexes);
      return {
        file: r.obj,
        quality: r.score,
        nameIndexes: nameFuzzy ? [...nameMatch.indexes] : [],
        dirIndexes: [],
      };
    });
  }
  const ranked = fuzzysort.go(q, pool, {
    keys: ["name", "path"],
    limit: LIMIT,
    threshold: 0.01,
    scoreFn: ([name, path]) => Math.max(name.score, 0.75 * path.score),
  });
  return ranked.map((r) => {
    const nameMatch = r[0];
    const pathMatch = r[1];
    const nameFuzzy = nameMatch.score > 0 && isFuzzyMatch(r.obj.name, q, nameMatch.indexes);
    const dirStr = compactDir(r.obj.path);
    // Highlight directory only when the query fuzzy-matched through the path (not purely in the filename).
    const usePathFuzzy =
      pathMatch.score > 0 &&
      nameMatch.score < pathMatch.score * 0.75 &&
      isFuzzyMatch(r.obj.path, q, pathMatch.indexes);
    return {
      file: r.obj,
      quality: r.score,
      nameIndexes: nameFuzzy ? [...nameMatch.indexes] : [],
      dirIndexes: usePathFuzzy ? mapPathIndexesToCompactDir(r.obj.path, dirStr, pathMatch.indexes) : [],
    };
  });
}

export const files = defineMode({
  id: "files",
  rank: 4,
  name: "Files",
  icon: modeIcons.files,
  prefix: "@f ",
  needs: ["fs_search", "files.open", "files.thumbs"],
  claim: (input) => {
    const q = input.trim();
    if (!q) return null;
    if (LOOKS_LIKE_PATH.test(q) || LOOKS_LIKE_FOLDER_WORD.test(q)) return { query: q };
    return null;
  },
  async results(query, { host, signal, prefixed }) {
    const q = query.trim();
    const dirsOnly = !prefixed && !LOOKS_LIKE_PATH.test(q);
    if (q && !(await waitForIdle(SEARCH_DEBOUNCE_MS, signal))) return [];
    const res = await host("fs_search", { query: q, limit: 80, maxDepth: 5 });
    if (signal.aborted) return [];
    return rankFiles(res.matches ?? [], query, dirsOnly).map(({ file, quality, nameIndexes, dirIndexes }): Item => {
      const dirStr = compactDir(file.path);
      return {
        id: file.path,
        title: highlightText(file.name, nameIndexes),
        subtitle: highlightText(dirStr, dirIndexes),
        icon: createElement(FileIcon, {
          path: file.path,
          kind: file.kind,
          name: file.name,
          host,
        }),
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
            run: () => copyOrThrow(file.path),
          },
        ],
      };
    });
  },
});
