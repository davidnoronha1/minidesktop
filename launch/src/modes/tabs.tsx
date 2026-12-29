// Open Chromium tabs via aerogel daemon's `--hub` channel (`tabs`).
// Filterable with `@t`, and also searched on non-empty queries when connected.

import fuzzysort from "fuzzysort";
import { modeIcons } from "../../../ui/launch/ModeIcons";
import type { TabInfo, TabList } from "../host";
import { defineMode, type Item, score } from "../mode";

const DEFAULT_LIMIT = 6;
const PREFIXED_LIMIT = 100;

function status(title: string): Item[] {
  return [{ id: "status", title, score: score.fallback, actions: [] }];
}

function originOf(url: string): string {
  if (!url) return "";
  try {
    const u = new URL(url);
    if (u.protocol === "http:" || u.protocol === "https:") return u.origin;
  } catch {}
  return "";
}

export function formatTabSubtitle(tab: TabInfo): string {
  if (!tab.url) return "";
  try {
    const u = new URL(tab.url);
    if (u.protocol === "http:" || u.protocol === "https:") {
      return u.hostname.replace(/^www\./, "");
    }
    return u.protocol.replace(/:$/, "");
  } catch {
    return tab.url;
  }
}

export function tabSearcher(list: TabInfo[]) {
  const byRecent = [...list].sort((a, b) => Number(b.active) - Number(a.active) || b.lastAccessed - a.lastAccessed);
  const snapshot = fuzzysort.snapshot(byRecent, { keys: ["title", "url"] });
  const order = new Map(byRecent.map((tab, idx) => [tab.id, idx]));

  function quality([title, url]: readonly { score: number }[], tab: TabInfo) {
    if (Math.max(title.score, url.score) < 0.5) return 0;
    const match = Math.max(title.score, 0.8 * url.score);
    const recency = byRecent.length > 1 ? 1 - (order.get(tab.id) ?? 0) / (byRecent.length - 1) : 1;
    return 0.92 * match + 0.08 * recency;
  }

  return (query: string, prefixed = false) => {
    const q = query.trim();
    if (!q) {
      return byRecent.slice(0, prefixed ? PREFIXED_LIMIT : DEFAULT_LIMIT).map((tab) => ({ tab, quality: 1 }));
    }
    return fuzzysort
      .go(q, snapshot, {
        limit: prefixed ? PREFIXED_LIMIT : DEFAULT_LIMIT,
        threshold: 0.01,
        scoreFn: (result) => quality(result, result.obj),
      })
      .map((result) => ({ tab: result.obj, quality: result.score }));
  };
}

export const tabs = defineMode({
  id: "tabs",
  name: "Browser tabs",
  icon: modeIcons.tabs,
  prefix: "@t ",
  activateOnPrefix: true,
  needs: ["tabs.list", "tabs.focus", "tabs.close"],
  // Show recent tabs on the default screen and search all tabs under `@t` or any query.
  claim: (input) => ({ query: input.trim() }),
  load: async (host): Promise<{
    available: boolean;
    connected: boolean;
    activeByWindow: Map<number, string>;
    favicons: Record<string, string>;
    search: ReturnType<typeof tabSearcher>;
  }> => {
    const res: TabList = await host("tabs.list", {}).catch(() => ({ available: false, connected: false, tabs: [], favicons: {} }));
    const activeByWindow = new Map<number, string>();
    for (const t of res.tabs) {
      if (t.active && t.title) activeByWindow.set(t.windowId, t.title);
    }
    return {
      available: res.available,
      connected: res.connected,
      activeByWindow,
      favicons: res.favicons ?? {},
      search: tabSearcher(res.tabs),
    };
  },
  results(query, { host, data, prefixed }) {
    if (!data.available) {
      return prefixed ? status("Browser tabs need the aerogel daemon restarted: log out and in") : [];
    }
    if (!data.connected) {
      return prefixed ? status("Load launch/chromium-tabs in Chromium to sync open tabs") : [];
    }
    const matches = data.search(query, prefixed);
    if (!matches.length) {
      return prefixed ? status(query ? "No matching tabs" : "No open tabs") : [];
    }
    return matches.map(({ tab, quality }): Item => {
      const origin = originOf(tab.url);
      const fav = tab.favIconUrl?.startsWith("data:image/")
        ? tab.favIconUrl
        : (origin && data.favicons[origin]?.startsWith("data:image/") ? data.favicons[origin] : "");
      return {
        id: `${tab.windowId}:${tab.id}`,
        title: tab.title || tab.url || "Untitled tab",
        subtitle: formatTabSubtitle(tab),
        icon: fav ? <img src={fav} alt="" /> : modeIcons.tabs,
        score: score.match(quality),
        actions: [
          {
            label: "Focus",
            run: () => host("tabs.focus", {
              id: tab.id,
              windowId: tab.windowId,
              windowTitle: data.activeByWindow.get(tab.windowId),
            }),
          },
          { label: "Close", run: () => host("tabs.close", { id: tab.id }) },
        ],
      };
    });
  },
});
