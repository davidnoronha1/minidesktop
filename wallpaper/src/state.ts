// What the app shows: a source of images, one of its images, and the view it is shown in.

import { batch, computed, effect, signal } from "@aerogel/ui/signals";
import { listFolder } from "./library.js";

export type ViewName = "start" | "grid" | "viewer" | "wallpaper";

export interface Recent {
  id: number;
  name: string;
  handle: FileSystemDirectoryHandle;
}

interface Source {
  name: string;
  /** A folder to scan, which `locked` says the browser no longer lets us read. */
  handle?: FileSystemDirectoryHandle;
  locked?: Recent;
  /** Or images already listed: all of a folder's, or files opened by hand. */
  images?: any[];
  isFolder: boolean;
}

export const view = signal<ViewName>("start");
export const source = signal<Source | null>(null);
export const recursive = signal(false);
export const recents = signal<Recent[]>([]);
export const message = signal("");
export const toolsOpen = signal(false);
export const index = signal(-1);

const NONE: any[] = [];
const scan = signal({ source: null as Source | null, items: NONE, error: "" });

effect(() => {
  const from = source.value;
  if (!from?.handle || from.locked) return undefined;
  let live = true;
  listFolder(from.handle, { recursive: recursive.value }).then(
    (items) => live && (scan.value = { source: from, items, error: "" }),
    (err) => live && (scan.value = { source: from, items: NONE, error: `Could not read ${from.name}: ${err.message}` }),
  );
  return () => {
    live = false;
  };
});

export const items = computed(() => {
  const from = source.value;
  if (from?.images) return from.images.filter((item) => recursive.value || !item.relPath.includes("/"));
  return scan.value.source === from ? scan.value.items : NONE;
});

export const item = computed(() => items.value[index.value]);

/** What the library says in place of images, or above them. */
export const status = computed(() => {
  const from = source.value;
  if (message.value || !from) return message.value;
  if (from.locked) return `Permission to read ${from.name} was not kept. Click Reopen to grant it again.`;
  if (from.handle && scan.value.source !== from) return `Scanning ${from.name}…`;
  if (from.handle && scan.value.error) return scan.value.error;
  if (items.value.length) return "";
  return from.isFolder ? `No images in ${from.name}${recursive.value ? " (including subfolders)" : ""}.` : "No images.";
});

export function show(name: ViewName) {
  batch(() => {
    view.value = name;
    message.value = "";
  });
}

export function openSource(next: Source, name: ViewName = "grid") {
  batch(() => {
    toolsOpen.value = false;
    source.value = next;
    index.value = name === "grid" ? -1 : 0;
    show(name);
  });
}

export function showImage(i: number) {
  batch(() => {
    toolsOpen.value = false;
    index.value = i;
    show("viewer");
  });
}

/** Goes to the next image, or the previous one with -1, in the same view. */
export function step(by: 1 | -1) {
  if (items.value[index.value + by]) index.value += by;
}
