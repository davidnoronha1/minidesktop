// Calls to md-launch. The functions are the table in src/host.zig; their types are here.

export interface AppInfo {
  id: string;
  name: string;
  generic: string;
  keywords: string;
  uses: number;
}

export interface FileMatch {
  path: string;
  name: string;
  size: number;
  mtimeMs: number;
  kind: string;
  mime: string;
  language: string;
}

export interface HostFunctions {
  "apps.list": (args?: {}) => AppInfo[];
  /** `data:` URLs by application id; one without an icon is left out. */
  "apps.icons": (args: { ids: string[] }) => Record<string, string>;
  "apps.launch": (args: { id: string }) => void;
  /** http and https only. */
  "open.url": (args: { url: string }) => void;
  /** Built-in root-scoped fuzzy file search. */
  "fs_search": (args: { query: string; limit?: number; maxDepth?: number }) => { matches: FileMatch[] };
  /** Built-in root-scoped file preview. */
  "fs_preview": (args: { path: string }) => { path: string; kind: string; mime: string; language: string; text: string; token: string; size: number };
  /** Built-in root-scoped read-only file grant (used for local markdown images, etc.). */
  "fs_open": (args: { path: string }) => { token: string; path: string; size: number; mtimeMs: number; read: boolean; write: boolean };
  /** Revoke a previously granted file token. */
  "fs_revoke": (args: { token: string }) => { ok: boolean };
  /** Opens a local file with xdg-open. */
  "files.open": (args: { path: string }) => void;
  /** Returns the active provider and model name from provider.json / defaults. */
  "chat.info": (args?: {}) => { provider: string; model: string };
  /** Streams an inline answer inside md-launch via ai.delta / ai.done / ai.error. */
  "chat.ask": (args: { prompt: string; id: number }) => { ok: boolean };
  /** Opens the chat window on a first question, or hands off an inline answer/session. */
  "chat.open": (args: { prompt: string; answer?: string }) => void;
}

export type HostFunction = keyof HostFunctions;

/** Calls the functions named in `Needs`. */
export type Host<Needs extends HostFunction = HostFunction> = <F extends Needs>(
  name: F,
  ...args: Parameters<HostFunctions[F]>
) => Promise<ReturnType<HostFunctions[F]>>;

/** A `host` that refuses everything a mode didn't ask for in its `needs`. */
export function limit<Needs extends HostFunction>(host: Host, needs: readonly Needs[]): Host<Needs> {
  return (name, ...args) =>
    needs.includes(name) ? host(name, ...args) : Promise.reject(new Error(`${name} is not in the mode's needs`));
}

export function connectHost(): Host {
  const bridge = () => (window as any).aerogel;
  return async (name, ...args) => {
    await bridge().ready;
    return bridge().call(name, args[0] ?? {});
  };
}
