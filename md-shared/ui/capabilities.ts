/** Typed contracts for optional Aerogel capabilities. Registration and permissions are host-owned. */
import type { FileCommands } from "./files";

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

export interface WindowInfo {
  id: number;
  title: string;
  appId: string;
  workspace: string;
  workspaceIdx: number | null;
  focused: boolean;
}

export interface WindowList {
  available: boolean;
  windows: WindowInfo[];
}

export interface TabInfo {
  id: number;
  windowId: number;
  title: string;
  url: string;
  favIconUrl: string;
  active: boolean;
  pinned: boolean;
  lastAccessed: number;
}

export interface TabList {
  available: boolean;
  connected: boolean;
  tabs: TabInfo[];
  favicons?: Record<string, string>;
}

export interface WindowCommands {
  "windows.list": (args: Record<string, never>) => WindowList;
  /** `data:` URLs by window `appId`; one without an icon is left out. */
  "windows.icons": (args: { ids: string[] }) => Record<string, string>;
  "windows.focus": (args: { id: number }) => void;
  "windows.close": (args: { id: number }) => void;
}

export interface TabCommands {
  "tabs.list": (args: Record<string, never>) => TabList;
  "tabs.focus": (args: { id: number; windowId: number; windowTitle?: string }) => void;
  "tabs.close": (args: { id: number }) => void;
}

export interface ClipboardCommands {
  "clipboard.list": (args: Record<string, never>) => string;
  "clipboard.preview": (args: { id: string }) => string;
  "clipboard.copy": (args: { id: string }) => void;
}

export interface ChatWindowCommands {
  /** Opens the chat window on a first question, or hands off an inline answer/session. */
  "chat.open": (args: { prompt: string; answer?: string }) => void;
}

/** What `launcher.Sources` in md-shared/src/launcher.zig offers. */
export interface LauncherCommands extends DesktopCommands, WindowCommands, TabCommands, ClipboardCommands, ChatWindowCommands,
  ChatCommands<"ai">, Omit<FileCommands, "fs_roots" | "fs_stat" | "fs_mkdir"> {}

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
