// Searches the web for whatever is in the box, when nothing better is found. `@s query` or
// `! query` searches it alone.

import { modeIcons } from "../../../ui/launch/ModeIcons";
import { defineMode, score } from "../mode";
import { searchUrl } from "./bangs";

export const web = defineMode({
  id: "web",
  name: "Web search",
  icon: modeIcons.web,
  prefix: "@s ",
  needs: ["open.url"],
  claim: (input) => {
    const bare = /^\s*!\s+(.*)$/.exec(input);
    if (bare) return { query: bare[1].trim(), exclusive: true };
    return input.trim() ? { query: input.trim() } : null;
  },
  results: (query, { host }) => !query ? [] : [
    {
      id: "search",
      title: `Search the web for “${query}”`,
      subtitle: "Brave Search",
      score: score.fallback,
      actions: [{ label: "Search", run: () => host("open.url", { url: searchUrl(query) }) }],
    },
  ],
});
