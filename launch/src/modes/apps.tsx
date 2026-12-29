// The installed applications, the most used ones first.

import fuzzysort from "fuzzysort";
import { AppIcon, modeIcons } from "../../../ui/launch/ModeIcons";
import type { AppInfo, Host } from "../host";
import { defineMode, type Item, score } from "../mode";

const LIMIT = 20;

export const apps = defineMode({
  id: "apps",
  name: "Applications",
  icon: modeIcons.apps,
  needs: ["apps.list", "apps.icons", "apps.launch"],
  claim: (input) => ({ query: input.trim() }),
  load: async (host) => searcher((await host("apps.list")).filter((app) => !app.actionOf)),
  results: (query, { host, data: search }) =>
    search(query).map((found) => appItem(found, found.app.generic, "Open", host)),
});

/** The row for an application, or for one of its actions. */
export const appItem = ({ app, quality }: { app: AppInfo; quality: number }, subtitle: string, label: string, host: Host<"apps.icons" | "apps.launch">): Item => ({
  id: app.id,
  title: app.name,
  subtitle,
  icon: <AppIcon id={app.id} host={host} />,
  score: score.match(quality),
  actions: [{ label, run: () => host("apps.launch", { id: app.id }) }],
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
