// Opening images and folders: from the pickers, recent folders, a drop, or the installed app.

import { ensurePermission } from "@aerogel/ui/storage";
import { IMAGE_EXTENSIONS, isImageName } from "/imageinfo.js";
import { droppedFolderItems, folderItem, inputFolderItems, recentFolders, rememberFolder } from "./library.js";
import { message, openSource, type Recent, recents, type ViewName } from "./state";

const picker = window as any; // TypeScript has no types for the pickers.

const refreshRecents = async () => {
  recents.value = await recentFolders().catch(() => []);
};
refreshRecents();

async function openFolder(handle: FileSystemDirectoryHandle) {
  openSource({ name: handle.name, handle, isFolder: true });
  await rememberFolder(handle).catch(() => {});
  await refreshRecents();
}

export function openFiles(handles: FileSystemHandle[], view: ViewName = "viewer") {
  const files = handles.filter((h) => h.kind === "file" && isImageName(h.name)) as FileSystemFileHandle[];
  if (files.length === 0) {
    message.value = "No images there. md-wallpaper opens PNG, JPEG, GIF, WebP, BMP, AVIF, SVG and TIFF files.";
    return;
  }
  const name = files.length === 1 ? files[0].name : `${files.length} images`;
  openSource({ name, images: files.map((h) => folderItem(h.name, () => h.getFile())), isFolder: false }, view);
}

export async function pickFolder() {
  try {
    await openFolder(await picker.showDirectoryPicker({ mode: "read" }));
  } catch (err: any) {
    if (err.name !== "AbortError") message.value = `Could not open folder: ${err.message}. Try Choose folder… instead.`;
  }
}

export async function pickFile() {
  const accept = { "image/*": IMAGE_EXTENSIONS.map((ext: string) => `.${ext}`) };
  try {
    openFiles(await picker.showOpenFilePicker({ types: [{ description: "Images", accept }] }));
  } catch (err: any) {
    if (err.name !== "AbortError") message.value = `Could not open file: ${err.message}`;
  }
}

export async function openRecent(recent: Recent) {
  const { name, handle } = recent;
  if (await ensurePermission(handle, "read")) await openFolder(handle);
  else openSource({ name, handle, locked: recent, isFolder: true });
}

/** A folder from <input type="file" webkitdirectory>. */
export function openInputFolder(files: File[]) {
  if (files.length === 0) return;
  openSource({ name: files[0].webkitRelativePath.split("/")[0], images: inputFolderItems(files), isFolder: true });
}

async function openFolderEntry(entry: FileSystemDirectoryEntry) {
  try {
    openSource({ name: entry.name, images: await droppedFolderItems(entry), isFolder: true });
  } catch (err: any) {
    message.value = `Could not read ${entry.name}: ${err.message}`;
  }
}

export async function openDropped(dataTransfer: DataTransfer) {
  // Everything is taken from the items before the first await, after which they are empty.
  const dropped: any[] = [...dataTransfer.items].filter((i) => i.kind === "file");
  const entry = dropped.map((i) => i.webkitGetAsEntry?.()).find((e) => e?.isDirectory);
  if (entry) return openFolderEntry(entry);
  const settled = await Promise.allSettled(dropped.map((i) => i.getAsFileSystemHandle()));
  const handles = settled.flatMap((r) => (r.status === "fulfilled" && r.value ? [r.value] : []));
  const folder = handles.find((h) => h.kind === "directory");
  if (folder) return openFolder(folder);
  if (handles.length) return openFiles(handles);
  message.value = "Drop an image or a folder from your file manager.";
}
