// Image sources: a folder the user picked (File System Access API, read-only)
// or files the launcher granted read-only through aerogel.
//
// An item is { name, relPath, folderName, path, getFile(), size, dims, format }.
// `path` is the absolute path a wallpaper command should use: the real path
// for launch files, and an assumed $HOME/Pictures/... path for folder files.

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
    items.push(folderItem(handle.name, rel, entry));
  }
  items.sort((a, b) => a.relPath.localeCompare(b.relPath, undefined, { numeric: true, sensitivity: "base" }));
  return items;
}

/**
 * An image picked or dropped on its own. The browser gives no path for it, so
 * it is treated like a folder image at the top of ~/Pictures.
 */
export function pickedFileItem(fileHandle) {
  return folderItem("", fileHandle.name, fileHandle);
}

function folderItem(folderName, relPath, fileHandle) {
  const parts = relPath.split("/");
  return {
    name: parts[parts.length - 1],
    relPath,
    folderName,
    path: assumedImagePath(folderName, relPath),
    format: extensionOf(relPath),
    size: 0,
    dims: null,
    getFile: () => fileHandle.getFile(),
  };
}

/**
 * Items for files granted by the launcher. `launchArgs.files` entries carry
 * the absolute path and a token that /_aerogel/file/<token> serves read-only.
 */
export function launchItems(files, fileUrl) {
  return files.map((f) => ({
    name: f.path.split("/").pop() || f.path,
    relPath: f.path.split("/").pop() || f.path,
    folderName: "",
    path: f.path,
    format: extensionOf(f.path),
    size: Number(f.size || 0),
    dims: null,
    getFile: () => fetch(fileUrl(f.token)).then((r) => {
      if (!r.ok) throw new Error(`HTTP ${r.status}`);
      return r.blob();
    }),
  }));
}
