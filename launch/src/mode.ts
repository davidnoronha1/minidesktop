// What a mode is. Modes live in modes/, one file each, and modes/index.ts lists them.

import type { ComponentChildren } from "preact";
import type { Host, HostFunction } from "./host";

/** Runs a choice. md-launch closes afterwards, unless there is new text for the box. */
export interface Action {
  label: string;
  run: () => void | { input: string } | Promise<void | { input: string }>;
}

export interface FileItemMeta {
  kind: "file";
  path: string;
  name: string;
  fileKind: string;
  mime: string;
  language: string;
  size: number;
  mtimeMs: number;
}

export interface Item {
  /** Unique within the mode, and the same each time for the same thing. */
  id: string;
  title: ComponentChildren;
  subtitle?: ComponentChildren;
  /** The mode's own icon if left out. */
  icon?: ComponentChildren;
  /** Optional typed metadata for rich preview panes. */
  meta?: FileItemMeta | { kind: "clipboard"; id: string; mime?: string };
  /** From `score`. */
  score: number;
  /** For Enter, then for Ctrl+Enter. */
  actions: [] | [Action, Action?];
  /** For a right click. */
  menu?: Action;
}

/** Puts the items of all modes in one order: answers, then matches by their mode's `rank`, then fallbacks. */
export const score = {
  /** The very thing that was asked for, such as a sum's result. */
  answer: 3,
  /** Something found, by how well it matches: 0 to 1. */
  match: (quality: number) => 1 + Math.min(1, Math.max(0, quality)),
  /** Something to do with any text at all. */
  fallback: 0,
};

/** The score from which a row counts as a real match: what a mode finds, not what it offers for anything. */
export const matched = score.match(0.5);

/** One row that only says something, such as why there is nothing to show. */
export const status = (title: string): Item[] => [{ id: "status", title, score: score.fallback, actions: [] }];

/** A mode's interest in the text in the box. */
export interface Claim {
  /** What `results` gets. */
  query: string;
  /** No other mode is asked. The first mode in the list to say so wins. */
  exclusive?: boolean;
}

export interface Context<Needs extends HostFunction, Data> {
  host: Host<Needs>;
  /** Aborted when the text changes. */
  signal: AbortSignal;
  /** What `load` returned. */
  data: Data;
  /** True when the mode was explicitly invoked via its `prefix`. */
  prefixed?: boolean;
}

export interface Mode<Needs extends HostFunction = never, Data = void> {
  id: string;
  name: string;
  icon: ComponentChildren;
  /** Text starting with this goes only to this mode, without the prefix. */
  prefix?: string;
  /** Activate a mode even when its prefix is entered without a trailing space. */
  activateOnPrefix?: boolean;
  /** Real matches of modes with a lower rank come first, however well others match. 3 if left out. */
  rank?: number;
  /** Shown only when no other mode found a real match, unless its prefix was typed. */
  fallback?: boolean;
  /** For text without the prefix: null if it is nothing for this mode. Runs at every key press, so
   * keep it cheap. Without it, a mode with a prefix answers only to that, and any other to everything. */
  claim?: (input: string) => Claim | null;
  /** The host functions it calls; `host` refuses any other. */
  needs?: readonly Needs[];
  /** Runs once, before the first `results`. */
  load?: (host: Host<Needs>) => Data | Promise<Data>;
  /** Return a plain array where possible: it is drawn at once. */
  results: (query: string, context: Context<Needs, Data>) => Item[] | Promise<Item[]>;
}

/** A mode of any kind, as the router keeps it. */
export type AnyMode = Mode<any, any>;

/** Checks a mode's types: `host` has just the functions in `needs`, and `data` is what `load` returns. */
export const defineMode = <const Needs extends HostFunction = never, Data = void>(mode: Mode<Needs, Data>) => mode;
