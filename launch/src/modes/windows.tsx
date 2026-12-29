// Open compositor windows (via niri IPC), shown above apps by default and filterable with `@w`.

import fuzzysort from "fuzzysort";
import { modeIcons, WindowIcon } from "../../../ui/launch/ModeIcons";
import type { WindowInfo, WindowList } from "../host";
import { defineMode, type Item, score } from "../mode";

const DEFAULT_LIMIT = 8;
const PREFIXED_LIMIT = 50;

function status(title: string): Item[] {
  return [{ id: "status", title, score: score.fallback, actions: [] }];
}

export function formatWindowSubtitle(win: WindowInfo): string {
  const ws = win.workspace
    ? (/^\d+$/.test(win.workspace) ? `ws ${win.workspace}` : win.workspace)
    : "";
  const app = win.appId && win.appId !== win.title ? win.appId : "";
  return [app, ws].filter(Boolean).join(" · ");
}

export function windowSearcher(list: WindowInfo[]) {
  const order = new Map(list.map((win, idx) => [win.id, idx]));
  const snapshot = fuzzysort.snapshot(list, { keys: ["title", "appId", "workspace"] });

  function quality([title, appId, workspace]: readonly { score: number }[], win: WindowInfo) {
    if (Math.max(title.score, appId.score, workspace.score) < 0.5) return 0;
    const match = Math.max(title.score, appId.score, 0.5 * workspace.score);
    const recency = list.length > 1 ? 1 - (order.get(win.id) ?? 0) / (list.length - 1) : 1;
    return 0.92 * match + 0.08 * recency;
  }

  return (query: string, prefixed = false) => {
    const q = query.trim();
    if (!q) {
      const cap = prefixed ? PREFIXED_LIMIT : DEFAULT_LIMIT;
      return list.slice(0, cap).map((window) => ({ window, quality: 1 }));
    }
    return fuzzysort
      .go(q, snapshot, {
        limit: PREFIXED_LIMIT,
        threshold: 0.01,
        scoreFn: (result) => quality(result, result.obj),
      })
      .map((result) => ({ window: result.obj, quality: result.score }));
  };
}

export const windows = defineMode({
  id: "windows",
  rank: 2,
  name: "Open windows",
  icon: modeIcons.windows,
  prefix: "@w ",
  activateOnPrefix: true,
  needs: ["windows.list", "windows.icons", "windows.focus", "windows.close"],
  claim: (input) => ({ query: input.trim() }),
  load: async (host): Promise<{ available: boolean; search: ReturnType<typeof windowSearcher> }> => {
    const res: WindowList = await host("windows.list", {}).catch(() => ({ available: false, windows: [] }));
    return { available: res.available, search: windowSearcher(res.windows) };
  },
  results(query, { host, data, prefixed }) {
    if (!data.available) {
      return prefixed ? status("Window search requires niri ($NIRI_SOCKET is not set)") : [];
    }
    const matches = data.search(query, prefixed);
    if (!matches.length) {
      return prefixed ? status(query ? "No matching windows" : "No open windows") : [];
    }
    return matches.map(({ window: win, quality }): Item => ({
      id: String(win.id),
      title: win.title || win.appId || "Untitled window",
      subtitle: formatWindowSubtitle(win),
      icon: win.appId ? <WindowIcon appId={win.appId} host={host} /> : modeIcons.windows,
      score: score.match(quality),
      actions: [
        { label: "Focus", run: () => host("windows.focus", { id: win.id }) },
        { label: "Close", run: () => host("windows.close", { id: win.id }) },
      ],
    }));
  },
});
