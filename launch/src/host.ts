import { connect, type ChatCommands, type Client, type DesktopCommands } from "../../md-shared/ui/capabilities";
import type { FileCommands } from "../../md-shared/ui/files";
export type { AppInfo } from "../../md-shared/ui/capabilities";
export type { DirEntry, FileMatch } from "../../md-shared/ui/files";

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

export interface HostFunctions extends DesktopCommands, ChatCommands<"ai">,
  Pick<FileCommands, "fs_search" | "fs_list" | "fs_preview" | "fs_open" | "fs_revoke" | "files.open" | "files.thumbs"> {
  "windows.list": (args: Record<string, never>) => WindowList;
  /** `data:` URLs by window `appId`; one without an icon is left out. */
  "windows.icons": (args: { ids: string[] }) => Record<string, string>;
  "windows.focus": (args: { id: number }) => void;
  "windows.close": (args: { id: number }) => void;
  "tabs.list": (args: Record<string, never>) => TabList;
  "tabs.focus": (args: { id: number; windowId: number; windowTitle?: string }) => void;
  "tabs.close": (args: { id: number }) => void;
  "clipboard.initial": (args: Record<string, never>) => string;
  "clipboard.list": (args: Record<string, never>) => string;
  "clipboard.preview": (args: { id: string }) => string;
  "clipboard.copy": (args: { id: string }) => void;
  /** Opens the chat window on a first question, or hands off an inline answer/session. */
  "chat.open": (args: { prompt: string; answer?: string }) => void;
}

export type HostFunction = keyof HostFunctions;

export type Host<Needs extends HostFunction = HostFunction> = Client<HostFunctions, Needs>;
export const connectHost = connect<HostFunctions>;

/** A `host` that refuses everything a mode didn't ask for in its `needs`. */
export function limit<Needs extends HostFunction>(host: Host, needs: readonly Needs[]): Host<Needs> {
  return (name, ...args) =>
    needs.includes(name) ? host(name, ...args) : Promise.reject(new Error(`${name} is not in the mode's needs`));
}
