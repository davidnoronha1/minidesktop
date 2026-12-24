import { openDB } from "idb";

const LIMIT = 10;
const db = openDB("md-pdf", 1, { upgrade: (db) => void db.createObjectStore("kv") });

interface Recent {
  handle: FileSystemFileHandle;
  name: string;
  opened: number;
}

export const getRecent = async (): Promise<Recent[]> => (await (await db).get("kv", "recent").catch(() => null)) ?? [];

export async function addRecent(handle: FileSystemFileHandle) {
  const kept: Recent[] = [{ handle, name: handle.name, opened: Date.now() }];
  for (const entry of await getRecent()) {
    if (!(await entry.handle.isSameEntry(handle).catch(() => true))) kept.push(entry);
  }
  await (await db).put("kv", kept.slice(0, LIMIT), "recent");
}
