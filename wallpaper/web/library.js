// Image sources, all read-only:
//  - a folder the user picked with the File System Access API (remembered between runs);
//  - files handed over one at a time: the file picker, a drop, or the installed app's
//    launchQueue. These are file handles; the page never gets a real path;
//  - a folder read through <input type="file" webkitdirectory> or a dropped folder entry
//    (webkitGetAsEntry). These work where the folder picker refuses a folder (Chromium blocks
//    ~/Downloads and the home folder there). They are not remembered.
//
// An item is { name, relPath, folderName, path, format, size, dims, getFile() }. `path` is the
// absolute path a wallpaper command should use. The page never sees a real path, so every item
// gets an assumed $HOME/Pictures/... path (see assumedImagePath).

import { assumedImagePath } from "./backends.js";
import { extensionOf, isImageName } from "./imageinfo.js";

const DB_NAME = "md-wallpaper";
const STORE = "recent-folders";
const MAX_RECENT = 8;

function openDb() {
  return new Promise((resolve, reject) => {
    const req = indexedDB.open(DB_NAME, 1);
    req.onupgradeneeded = () => req.result.createObjectStore(STORE, { keyPath: "id", autoIncrement: true });
    req.onsuccess = () => resolve(req.result);
    req.onerror = () => reject(req.error);
  });
}

function dbRun(mode, fn) {
  return openDb().then(
    (db) =>
      new Promise((resolve, reject) => {
        const tx = db.transaction(STORE, mode);
        const req = fn(tx.objectStore(STORE));
        tx.oncomplete = () => {
          db.close();
          resolve(req ? req.result : undefined);
        };
        tx.onerror = () => {
          db.close();
          reject(tx.error);
        };
      })
  );
}

/** Recent folder records, newest first: [{ id, name, handle, opened }]. */
export async function recentFolders() {
  const rows = (await dbRun("readonly", (s) => s.getAll())) || [];
  return rows.sort((a, b) => b.opened - a.opened);
}

/** Remembers a picked folder handle, de-duplicated by identity, newest kept. */
export async function rememberFolder(handle) {
  const existing = await recentFolders();
  for (const row of existing) {
    if (await row.handle.isSameEntry(handle)) {
      await dbRun("readwrite", (s) => s.delete(row.id));
    }
  }
  await dbRun("readwrite", (s) => s.add({ name: handle.name, handle, opened: Date.now() }));
  const all = await recentFolders();
  for (const row of all.slice(MAX_RECENT)) {
    await dbRun("readwrite", (s) => s.delete(row.id));
  }
}

/** Current read permission, asking only when called from a user gesture. */
export async function ensureReadPermission(handle, { ask = false } = {}) {
  const opts = { mode: "read" };
  if ((await handle.queryPermission(opts)) === "granted") return true;
  if (!ask) return false;
  return (await handle.requestPermission(opts)) === "granted";
}

async function* walk(dir, prefix, recursive) {
  for await (const entry of dir.values()) {
    if (entry.name.startsWith(".")) continue;
    const rel = prefix ? `${prefix}/${entry.name}` : entry.name;
    if (entry.kind === "file") {
      if (isImageName(entry.name)) yield { entry, rel };
    } else if (recursive) {
      yield* walk(entry, rel, recursive);
    }
  }
}

/** Lists the image files of a folder handle. */
export async function listFolder(handle, { recursive = false } = {}) {
  const items = [];
  for await (const { entry, rel } of walk(handle, "", recursive)) {
    items.push(folderItem(handle.name, rel, () => entry.getFile(), 0));
  }
  return sortItems(items);
}

/**
 * An image picked or dropped on its own. The browser gives no path for it, so
 * it is treated like a folder image at the top of ~/Pictures.
 */
export function pickedFileItem(fileHandle) {
  return folderItem("", fileHandle.name, () => fileHandle.getFile(), 0);
}

function folderItem(folderName, relPath, getFile, size) {
  const parts = relPath.split("/");
  return {
    name: parts[parts.length - 1],
    relPath,
    folderName,
    path: assumedImagePath(folderName, relPath),
    format: extensionOf(relPath),
    size: size || 0,
    dims: null,
    getFile,
  };
}

const isHidden = (name) => name.startsWith(".");

/**
 * Items for a folder read through <input webkitdirectory>. Every image is returned, nested
 * ones included, so the Subfolders toggle can filter without reading again.
 */
export function inputFolderItems(files) {
  const items = [];
  for (const file of files) {
    const parts = (file.webkitRelativePath || file.name).split("/");
    const rel = parts.slice(1);
    if (rel.length === 0 || rel.some(isHidden) || !isImageName(file.name)) continue;
    items.push(folderItem(parts[0], rel.join("/"), () => Promise.resolve(file), file.size));
  }
  return sortItems(items);
}

/**
 * Items for a dropped folder entry (from DataTransferItem.webkitGetAsEntry). Reads every
 * level, so Subfolders can filter afterwards. The files are read only when an item is opened.
 */
export async function droppedFolderItems(dirEntry) {
  const items = [];
  const readAll = (reader) =>
    new Promise((resolve, reject) => {
      const out = [];
      const next = () =>
        reader.readEntries((batch) => {
          if (batch.length === 0) resolve(out);
          else {
            out.push(...batch);
            next();
          }
        }, reject);
      next();
    });
  const fileOf = (entry) => new Promise((resolve, reject) => entry.file(resolve, reject));
  async function walk(dir, prefix) {
    for (const entry of await readAll(dir.createReader())) {
      if (isHidden(entry.name)) continue;
      const rel = prefix ? `${prefix}/${entry.name}` : entry.name;
      if (entry.isFile) {
        if (isImageName(entry.name)) items.push(folderItem(dirEntry.name, rel, () => fileOf(entry), 0));
      } else if (entry.isDirectory) {
        await walk(entry, rel);
      }
    }
  }
  await walk(dirEntry, "");
  return sortItems(items);
}

function sortItems(items) {
  return items.sort((a, b) => a.relPath.localeCompare(b.relPath, undefined, { numeric: true, sensitivity: "base" }));
}

