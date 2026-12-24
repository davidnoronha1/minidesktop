// The filesystem, through aerogel's built-in fs_* functions.

async function call(name: string, request: Record<string, unknown> = {}) {
  const reply = await (window as any).aerogel.callFn(name, new TextEncoder().encode(JSON.stringify(request)));
  return JSON.parse(new TextDecoder().decode(reply));
}

export interface Entry {
  name: string;
  kind: string;
  size: number;
}

const byKindThenName = (a: Entry, b: Entry) =>
  Number(b.kind === "directory") - Number(a.kind === "directory") ||
  a.name.toLowerCase().localeCompare(b.name.toLowerCase());

export const list = async (path: string): Promise<Entry[]> =>
  (await call("fs_list", { path })).entries.sort(byKindThenName);
export const makeFolder = (path: string) => call("fs_mkdir", { path });
export const stat = (path: string) => call("fs_stat", { path });
export const homeFolder = async (): Promise<string> => (await call("fs_roots")).home || "/";

/** `name` in the folder `dir`, or `name` itself if it is absolute, without . and .. parts. */
export function resolve(dir: string, name: string) {
  const parts: string[] = [];
  for (const part of (name.startsWith("/") ? name : `${dir}/${name}`).split("/")) {
    if (part === "..") parts.pop();
    else if (part && part !== ".") parts.push(part);
  }
  return `/${parts.join("/")}`;
}

/** Where --filename points: the folder to show, and the name of the file in it. */
export async function startAt(filename: string) {
  const { exists, kind } = await stat(filename);
  if (exists && kind === "directory") return { folder: filename, name: "" };
  const cut = filename.lastIndexOf("/") + 1;
  return { folder: filename.slice(0, cut), name: filename.slice(cut) };
}

export function formatSize(bytes: number) {
  if (bytes < 1024) return `${bytes} B`;
  const units = ["KB", "MB", "GB", "TB"];
  let v = bytes / 1024;
  let i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return `${v.toFixed(v < 10 ? 1 : 0)} ${units[i]}`;
}
