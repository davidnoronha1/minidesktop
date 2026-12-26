// The filesystem, through aerogel's built-in fs_* functions.
export { formatSize } from "../../ui/format";

import { connect } from "../../md-shared/ui/capabilities";
import type { FileCommands, DirEntry } from "../../md-shared/ui/files";

const call = connect<Pick<FileCommands, "fs_list" | "fs_mkdir" | "fs_stat" | "fs_roots">>();
export type Entry = DirEntry;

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
