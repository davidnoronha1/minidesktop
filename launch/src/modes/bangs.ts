// `!gh zig` or `zig !gh`: searches one site. Bangs that aren't in the list go to Brave Search, which
// knows thousands.

import { modeIcons } from "../../../ui/launch/ModeIcons";
import type { Host } from "../host";
import { defineMode, type Item, score } from "../mode";

/** `url` has %s where the search goes. */
interface Bang {
  key: string;
  name: string;
  url: string;
}

const list: Bang[] = [
  { key: "g", name: "Google", url: "https://www.google.com/search?q=%s" },
  { key: "gh", name: "GitHub", url: "https://github.com/search?q=%s" },
  { key: "yt", name: "YouTube", url: "https://www.youtube.com/results?search_query=%s" },
  { key: "w", name: "Wikipedia", url: "https://en.wikipedia.org/w/index.php?search=%s" },
  { key: "gm", name: "Google Maps", url: "https://www.google.com/maps/search/%s" },
  { key: "gi", name: "Google Images", url: "https://www.google.com/search?udm=2&q=%s" },
  { key: "r", name: "Reddit", url: "https://www.reddit.com/search/?q=%s" },
  { key: "so", name: "Stack Overflow", url: "https://stackoverflow.com/search?q=%s" },
  { key: "mdn", name: "MDN", url: "https://developer.mozilla.org/en-US/search?q=%s" },
  { key: "npm", name: "npm", url: "https://www.npmjs.com/search?q=%s" },
  { key: "aw", name: "ArchWiki", url: "https://wiki.archlinux.org/index.php?search=%s" },
];

export const searchUrl = (query: string) => `https://search.brave.com/search?q=${encodeURIComponent(query)}`;

export interface Parsed {
  /** Without the `!`. */
  word: string;
  query: string;
  /** Something follows the bang, so it is typed to its end. */
  finished: boolean;
}

/** The bang at the start or the end of `input`. A `!` alone before the text is no bang: it is a
 * web search, like `@s`. */
export function parseBang(input: string): Parsed | null {
  const first = /^\s*!(\S*)(\s+(.*))?$/.exec(input);
  if (first && !first[1] && first[2] !== undefined) return null;
  if (first) return { word: first[1].toLowerCase(), query: (first[3] ?? "").trim(), finished: first[2] !== undefined };
  const last = /^(.*\S)\s+!(\S+)\s*$/.exec(input);
  return last && { word: last[2].toLowerCase(), query: last[1].trim(), finished: false };
}

/** The site's search, or its front page if there is nothing to search for. */
export const bangUrl = (bang: Bang, query: string) =>
  query ? bang.url.replace("%s", () => encodeURIComponent(query)) : new URL(bang.url).origin;

function candidates({ word, finished }: Parsed): Bang[] {
  const exact = list.filter((bang) => bang.key === word);
  if (finished) return exact;
  const others = list.filter((bang) => bang.key !== word && (bang.key.startsWith(word) || bang.name.toLowerCase().startsWith(word)));
  return [...exact, ...others];
}

export const bangs = defineMode({
  id: "bangs",
  name: "Search a site",
  icon: modeIcons.bangs,
  needs: ["open.url"],
  claim: (input) => (parseBang(input) ? { query: input, exclusive: true } : null),
  results(input, { host }) {
    const parsed = parseBang(input)!;
    const { word, query, finished } = parsed;
    const open = (url: string) => ({ label: "Open", run: () => host("open.url", { url }) });
    const items: Item[] = candidates(parsed).map((bang) => ({
      id: bang.key,
      title: query ? `Search ${bang.name} for “${query}”` : bang.name,
      subtitle: `!${bang.key}`,
      score: score.match(1),
      actions:
        query || finished
          ? [open(bangUrl(bang, query))]
          : [{ label: "Choose", run: () => ({ input: `!${bang.key} ` }) }, open(bangUrl(bang, ""))],
    }));
    if (word && !items.some((item) => item.id === word)) items.push(unknown(word, query, host));
    return items;
  },
});

const unknown = (word: string, query: string, host: Host<"open.url">): Item => ({
  id: "brave",
  title: query ? `Search !${word} for “${query}”` : `!${word}`,
  subtitle: "through Brave Search",
  score: score.fallback,
  actions: [{ label: "Open", run: () => host("open.url", { url: searchUrl(`!${word} ${query}`.trim()) }) }],
});
