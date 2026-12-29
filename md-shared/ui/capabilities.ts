/** Typed contracts for optional Aerogel capabilities. Registration and permissions are host-owned. */
export interface AppInfo {
  id: string;
  /** The application's name if this is one of its actions, such as "New window", else empty. */
  actionOf: string;
  name: string;
  generic: string;
  keywords: string;
  uses: number;
}

export interface DesktopCommands {
  "apps.list": (args?: {}) => AppInfo[];
  /** `data:` URLs by application id; one without an icon is left out. */
  "apps.icons": (args: { ids: string[] }) => Record<string, string>;
  "apps.launch": (args: { id: string }) => void;
  /** http and https only. */
  "open.url": (args: { url: string }) => void;
}

export type ChatCommands<Name extends string> = {
  [K in `${Name}.init`]: (args?: {}) => {
    provider: string; model: string; initialPrompt: string | null; initialAnswer: string | null;
  };
} & {
  [K in `${Name}.send`]: (args: { prompt: string; id?: number }) => { ok: boolean };
} & {
  [K in `${Name}.cancel`]: (args?: { id?: number }) => void;
};

type Commands<T> = { [K in keyof T]: (...args: never[]) => unknown };
export type Client<T extends Commands<T>, Names extends keyof T = keyof T> = <K extends Names>(
  name: K, ...args: Parameters<T[K]>
) => Promise<ReturnType<T[K]>>;

interface Bridge {
  ready: Promise<unknown>;
  call(name: string, input: unknown): Promise<unknown>;
  onMessage(name: string, handler: (event: any) => void): () => void;
}

function bridge() {
  const value = (globalThis as typeof globalThis & { aerogel?: Bridge }).aerogel;
  if (!value) throw new Error("Aerogel bridge unavailable");
  return value;
}

export function connect<T extends Commands<T>>(): Client<T> {
  return async <K extends keyof T>(name: K, ...args: Parameters<T[K]>) => {
    const api = bridge();
    await api.ready;
    return api.call(String(name), args[0] ?? {}) as Promise<ReturnType<T[K]>>;
  };
}

/** Resolve to null on user cancellation. A choice does not expand filesystem permissions. */
let nextId = 0;
export async function pickFolder(name = "dialogs"): Promise<string | null> {
  const api = bridge();
  await api.ready;
  const id = ++nextId;
  return new Promise((resolve, reject) => {
    const off = api.onMessage(name + ".result", (result: { id: number; path: string | null; error?: string }) => {
      if (result.id !== id) return;
      off();
      if (result.error) reject(new Error(result.error));
      else resolve(result.path);
    });
    api.call(name + ".pickFolder", { id }).catch((error) => { off(); reject(error); });
  });
}
