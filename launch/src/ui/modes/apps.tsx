// The installed applications, the most used ones first.

import { signal } from "@aerogel/ui/signals";
import fuzzysort from "fuzzysort";
import { AppWindow } from "lucide-preact";
import { useEffect } from "preact/hooks";
import type { AppInfo, Host } from "../host";
import { defineMode, type Item, score } from "../mode";

const LIMIT = 20;

export const apps = defineMode({
  id: "apps",
  name: "Applications",
  icon: <AppWindow />,
  needs: ["apps.list", "apps.icons", "apps.launch"],
  claim: (input) => ({ query: input.trim() }),
  load: async (host) => searcher(await host("apps.list")),
  results: (query, { host, data: search }) =>
    search(query).map(({ app, quality }): Item => ({
      id: app.id,
      title: app.name,
      subtitle: app.generic,
      icon: <AppIcon id={app.id} host={host} />,
      score: score.match(quality),
      actions: [{ label: "Open", run: () => host("apps.launch", { id: app.id }) }],
    })),
});

export function searcher(list: AppInfo[]) {
  const byUse = [...list].sort((a, b) => b.uses - a.uses || a.name.localeCompare(b.name));
  const snapshot = fuzzysort.snapshot(byUse, { keys: ["name", "generic", "keywords"] });
  const most = Math.max(1, byUse[0]?.uses ?? 0);

  /** A match in the name counts for more than one elsewhere, and use decides between close ones. */
  function quality([name, generic, keywords]: readonly { score: number }[], app: AppInfo) {
    // Below fuzzysort's 0.5 for a good match, the letters are only scattered about.
    if (Math.max(name.score, generic.score, keywords.score) < 0.5) return 0;
    const match = Math.max(name.score, 0.7 * generic.score, 0.6 * keywords.score);
    return 0.85 * match + 0.15 * (Math.log1p(app.uses) / Math.log1p(most));
  }

  return (query: string) => {
    if (!query) return byUse.slice(0, LIMIT).map((app) => ({ app, quality: 1 }));
    return fuzzysort
      .go(query, snapshot, { limit: LIMIT, threshold: 0.01, scoreFn: (result) => quality(result, result.obj) })
      .map((result) => ({ app: result.obj, quality: result.score }));
  };
}

/** By application; undefined until asked for, null without one. */
const icons = signal<Record<string, string | null>>({});
let wanted: string[] = [];

/** Asks for the icons of all rows drawn together in one call. */
function wantIcon(id: string, host: Host<"apps.icons">) {
  if (id in icons.peek() || wanted.includes(id)) return;
  if (wanted.push(id) > 1) return;
  setTimeout(async () => {
    const ids = wanted;
    wanted = [];
    const found = await host("apps.icons", { ids }).catch(() => ({}) as Record<string, string>);
    icons.value = { ...icons.peek(), ...Object.fromEntries(ids.map((id) => [id, found[id] ?? null])) };
  });
}

function AppIcon({ id, host }: { id: string; host: Host<"apps.icons"> }) {
  useEffect(() => wantIcon(id, host), [id]);
  const url = icons.value[id];
  if (url === undefined) return null;
  return url ? <img src={url} alt="" /> : <AppWindow />;
}
