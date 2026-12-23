// IndexedDB and File System Access helpers shared by the web apps.

/**
 * One object store of the database `name` (`options` as for createObjectStore). Returns
 * run(mode, fn), which makes the request fn(store) in its own transaction and resolves with the
 * request's result once the transaction is complete.
 */
export function idbStore(name, store, options) {
  const open = () =>
    new Promise((resolve, reject) => {
      const req = indexedDB.open(name, 1);
      req.onupgradeneeded = () => req.result.createObjectStore(store, options);
      req.onsuccess = () => resolve(req.result);
      req.onerror = () => reject(req.error);
    });
  return async (mode, fn) => {
    const db = await open();
    return new Promise((resolve, reject) => {
      const tx = db.transaction(store, mode);
      const req = fn(tx.objectStore(store));
      tx.oncomplete = () => {
        db.close();
        resolve(req.result);
      };
      tx.onerror = () => {
        db.close();
        reject(tx.error);
      };
    });
  };
}

/** Whether `handle` may be used in `mode`. With `ask` (needs a user gesture), asks if it may not. */
export async function ensurePermission(handle, mode, ask = true) {
  if ((await handle.queryPermission({ mode })) === "granted") return true;
  return ask && (await handle.requestPermission({ mode })) === "granted";
}

/**
 * Replaces the content of `handle`. createWritable() writes a swap file and renames it over the
 * original on close, so a failed write leaves the old file in place.
 */
export async function writeFile(handle, data) {
  const writable = await handle.createWritable();
  try {
    await writable.write(data);
    await writable.close();
  } catch (err) {
    await writable.abort().catch(() => {});
    throw err;
  }
}
