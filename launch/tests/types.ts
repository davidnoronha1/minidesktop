// Checked by `bun run typecheck`, never run: `host` has only the functions in a mode's `needs`.

import { defineMode } from "../src/ui/mode";

export const example = defineMode({
  id: "example",
  name: "Example",
  icon: null,
  needs: ["apps.list"],
  load: async () => 42,
  results: (_, { host, data }) => {
    const answer: number = data;
    host("apps.list");
    // @ts-expect-error: not in needs
    host("open.url", { url: `https://example.com/${answer}` });
    return [];
  },
});
