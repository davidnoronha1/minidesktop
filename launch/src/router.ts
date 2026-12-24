// Sends the text in the box to the modes that want it, and puts their items in one list.

import { type Host, limit } from "./host";
import type { AnyMode, Claim, Item } from "./mode";

export interface Row extends Item {
  /** Unique among all modes. */
  key: string;
  mode: AnyMode;
}

export interface Route {
  mode: AnyMode;
  query: string;
}

function claimOf(mode: AnyMode, input: string): Claim | null {
  if (mode.prefix && input.startsWith(mode.prefix)) return { query: input.slice(mode.prefix.length).trim(), exclusive: true };
  if (mode.claim) return mode.claim(input);
  return mode.prefix ? null : { query: input };
}

/** Which modes get the text, and what each of them gets. */
export function route(input: string, modes: readonly AnyMode[]): Route[] {
  const routes: Route[] = [];
  for (const mode of modes) {
    const claim = claimOf(mode, input);
    if (claim?.exclusive) return [{ mode, query: claim.query }];
    if (claim) routes.push({ mode, query: claim.query });
  }
  return routes;
}

const isPromise = <T,>(value: T | Promise<T>): value is Promise<T> => typeof (value as any)?.then === "function";

interface Loaded {
  host: Host<any>;
  /** `data`, or a promise of it until it is there. */
  data: any;
}

export function createRouter(modes: readonly AnyMode[], host: Host, show: (rows: Row[]) => void) {
  const loaded = new Map<AnyMode, Loaded>();
  let current = new AbortController();
  let routes: Route[] = [];

  function load(mode: AnyMode): Loaded {
    const known = loaded.get(mode);
    if (known) return known;
    const own: Loaded = { host: limit(host, mode.needs ?? []), data: undefined };
    loaded.set(mode, own);
    try {
      own.data = mode.load?.(own.host);
    } catch (error) {
      own.data = Promise.reject(error);
    }
    if (isPromise(own.data)) own.data.then((data: unknown) => { own.data = data; }, () => {});
    return own;
  }

  /** An array if the mode can answer at once. */
  function ask({ mode, query }: Route, signal: AbortSignal): Item[] | Promise<Item[]> {
    const { host, data } = load(mode);
    const results = (data: unknown) => mode.results(query, { host, signal, data });
    return isPromise(data) ? data.then((ready) => (signal.aborted ? [] : results(ready))) : results(data);
  }

  return {
    /** Calls `show` before returning, then again for each mode that needed longer. */
    search(input: string) {
      current.abort();
      const { signal } = (current = new AbortController());
      routes = route(input, modes);
      const rows: Row[] = [];
      const add = (mode: AnyMode, items: Item[]) => {
        for (const item of items) rows.push({ ...item, mode, key: `${mode.id}:${item.id}` });
        // Stable: equal scores stay in the order the modes gave them.
        rows.sort((a, b) => b.score - a.score);
      };
      const failed = (mode: AnyMode, error: unknown) => {
        if (!signal.aborted) console.error(`mode ${mode.id}:`, error);
      };
      for (const r of routes) {
        try {
          const items = ask(r, signal);
          if (!isPromise(items)) {
            add(r.mode, items);
            continue;
          }
          items.then((late) => {
            if (signal.aborted) return;
            add(r.mode, late);
            show([...rows]);
          }).catch((error) => failed(r.mode, error));
        } catch (error) {
          failed(r.mode, error);
        }
      }
      show([...rows]);
    },

    /** Resolves once the modes that got the current text are loaded and have had the chance to
     * answer, so that a quick Enter doesn't choose from half a list. */
    async ready() {
      await Promise.allSettled(routes.map(({ mode }) => load(mode).data));
      await new Promise((resolve) => setTimeout(resolve));
    },
  };
}
