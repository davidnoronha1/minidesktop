// Searches the web for whatever is in the box, when nothing better is found.

import { modeIcons } from "../../../ui/launch/ModeIcons";
import { defineMode, score } from "../mode";
import { searchUrl } from "./bangs";

export const web = defineMode({
  id: "web",
  name: "Web search",
  icon: modeIcons.web,
  needs: ["open.url"],
  claim: (input) => (input.trim() ? { query: input.trim() } : null),
  results: (query, { host }) => [
    {
      id: "search",
      title: `Search the web for “${query}”`,
      subtitle: "Brave Search",
      score: score.fallback,
      actions: [{ label: "Search", run: () => host("open.url", { url: searchUrl(query) }) }],
    },
  ],
});
