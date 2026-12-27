// Lists available `@` mode prefixes (derived from registered modes) when typing `@...`.

import { type AnyMode, defineMode, type Item, score } from "../mode";

export interface MentionMatch {
  mode: AnyMode;
  /** Exact leading token in the input, e.g. "@fs" or "@ai". */
  token: string;
  /** True once followed by whitespace and/or query text (the mode is actively running). */
  active: boolean;
}

function prefixWord(mode: AnyMode): string | null {
  if (!mode.prefix || !mode.prefix.startsWith("@")) return null;
  return mode.prefix.trim().toLowerCase();
}

/** Matches a valid registered `@` prefix at the start of `input` (with or without trailing query). */
export function matchMentionPrefix(input: string, allModes: readonly AnyMode[]): MentionMatch | null {
  const m = /^\s*(@[a-z0-9_-]+)(\s|$)/i.exec(input);
  if (!m) return null;
  const word = m[1].toLowerCase();
  const found = allModes.find((mode) => prefixWord(mode) === word);
  if (!found) return null;
  return {
    mode: found,
    token: m[1],
    active: m[2].length > 0 || !!found.activateOnPrefix,
  };
}

/** Builds the `@` autocomplete mode from whatever modes declare an `@` prefix. */
export function createMentionsMode(allModes: readonly AnyMode[]) {
  const prefixed = allModes.filter((m) => prefixWord(m) !== null);

  return defineMode({
    id: "mentions",
    name: "Modes",
    icon: null,
    claim: (input) => {
      const m = /^\s*@([a-z0-9_-]*)$/i.exec(input);
      if (prefixed.some((mode) => mode.activateOnPrefix && input === mode.prefix?.trimEnd())) return null;
      return m ? { query: m[1].toLowerCase(), exclusive: true } : null;
    },
    results(word) {
      const matches = prefixed.filter((mode) => {
        const tag = prefixWord(mode)!.slice(1);
        return !word || tag.startsWith(word) || mode.name.toLowerCase().startsWith(word);
      });

      if (!matches.length) {
        const available = prefixed.map((m) => m.prefix!.trim()).join(", ");
        return [
          {
            id: "unknown",
            title: `Unknown command “@${word}”`,
            subtitle: `Available: ${available}`,
            score: score.fallback,
            actions: [{ label: "Show all", run: () => ({ input: "@" }) }],
          },
        ];
      }

      return matches.map((mode): Item => {
        const tag = prefixWord(mode)!;
        const exact = word === tag.slice(1);
        return {
          id: mode.id,
          title: mode.name,
          subtitle: tag,
          icon: mode.icon,
          score: score.match(exact ? 1 : 0.8),
          actions: [{ label: "Use", run: () => ({ input: mode.prefix! }) }],
        };
      });
    },
  });
}
