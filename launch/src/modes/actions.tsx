// What applications offer besides opening, from the `Actions` in their `.desktop` files: "New window".

import { AppIcon, modeIcons } from "../../../ui/launch/ModeIcons";
import { defineMode, type Item, score } from "../mode";
import { searcher } from "./apps";

export const actions = defineMode({
  id: "actions",
  rank: 1,
  name: "Actions",
  icon: modeIcons.actions,
  needs: ["apps.list", "apps.icons", "apps.launch"],
  // Only searched: there are too many to list before anything is typed.
  claim: (input) => (input.trim() ? { query: input.trim() } : null),
  load: async (host) => searcher((await host("apps.list")).filter((app) => app.actionOf)),
  results: (query, { host, data: search }) =>
    search(query).map(({ app, quality }): Item => ({
      id: app.id,
      title: app.name,
      subtitle: app.actionOf,
      icon: <AppIcon id={app.id} host={host} />,
      score: score.match(quality),
      actions: [{ label: "Run", run: () => host("apps.launch", { id: app.id }) }],
    })),
});
