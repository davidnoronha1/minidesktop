import type { Client } from "./capabilities";

// Aerogel installs launchArgs before the first page script runs.
export interface LaunchFile {
  path: string;
  token: string;
  etag: string;
  size: number;
  write: boolean;
}

export function launchFiles(): LaunchFile[] {
  return (globalThis as typeof globalThis & {
    aerogel?: { launchArgs?: { files?: LaunchFile[] } };
  }).aerogel?.launchArgs?.files ?? [];
}

export function fileName(file: LaunchFile) {
  return file.path.slice(file.path.lastIndexOf("/") + 1);
}

export function fileUrl(file: LaunchFile) {
  return fileUrlOf(file.token);
}

export function fileUrlOf(token: string): string {
  const bridge = (globalThis as typeof globalThis & { aerogel?: { fileUrl?: (t: string) => string } }).aerogel;
  return bridge?.fileUrl ? bridge.fileUrl(token) : `/_aerogel/file/${token}`;
}

export interface FileMatch {
  path: string;
  name: string;
  size: number;
  mtimeMs: number;
  kind: string;
  mime: string;
  language: string;
}

export interface DirEntry {
  name: string;
  kind: string;
  size: number;
  mtimeMs: number;
}

export interface FileCommands {
  fs_roots: (args?: {}) => { home: string; roots: { path: string; access: "read" | "read_write" }[] };
  fs_stat: (args: { path: string }) => { exists: boolean; kind: string; size: number; mtimeMs: number; mode: number; access: string };
  fs_mkdir: (args: { path: string }) => { path: string };
  "files.reveal": (args: { path: string }) => void;
  /** Built-in root-scoped fuzzy file search. */
  "fs_search": (args: { query: string; limit?: number; maxDepth?: number; root?: string; refresh?: boolean }) => { matches: FileMatch[] };
  /** Built-in root-scoped directory listing. */
  "fs_list": (args: { path: string }) => { entries: DirEntry[] };
  /** Built-in root-scoped file preview. */
  "fs_preview": (args: { path: string }) => { path: string; kind: string; mime: string; language: string; text: string; token: string; size: number };
  /** Built-in root-scoped file grant, writable only when authorized. */
  "fs_open": (args: { path: string }) => { token: string; path: string; etag: string; size: number; mtimeMs: number; mode: number; read: boolean; write: boolean };
  /** Revoke a previously granted file token. */
  "fs_revoke": (args: { token: string }) => { ok: boolean };
  /** Opens a local file with xdg-open. */
  "files.open": (args: { path: string }) => void;
  /** Existing freedesktop cached thumbnails as `data:image/png;base64,...` URLs keyed by absolute path. */
  "files.thumbs": (args: { paths: string[] }) => Record<string, string>;
}

/** Own preview grants until disposal, including late results from pending requests. */
export function grantScope(host: Client<FileCommands, "fs_revoke">) {
  const owned = new Set<string>();
  let disposed = false;
  function release(token: string) {
    if (owned.delete(token)) void host("fs_revoke", { token }).catch(() => {});
  }
  return {
    keep(token: string) {
      if (token) owned.add(token);
      if (disposed) release(token);
      return !disposed;
    },
    release,
    dispose() {
      disposed = true;
      owned.forEach(release);
    },
  };
}

export async function grantChanged(grant: LaunchFile) {
  const response = await fetch(fileUrl(grant), { method: "HEAD" });
  if (response.status === 412) return true;
  if (!response.ok) throw new Error(`File unavailable (HTTP ${response.status})`);
  return false;
}

/** False means an ETag conflict. A force write requires a separate caller decision. */
export async function writeGrantBytes(grant: LaunchFile, body: BodyInit, force = false) {
  if (!grant.write) throw new Error("Read-only file grant");
  const response = await fetch(fileUrl(grant), {
    method: "PUT",
    headers: force ? { "X-Aerogel-Force": "1" } : { "If-Match": grant.etag },
    body,
  });
  if (!force && response.status === 412) return false;
  if (!response.ok) throw new Error(`Could not write file (HTTP ${response.status})`);
  const updated = await response.json();
  Object.assign(grant, { etag: updated.etag, size: updated.size });
  return true;
}
