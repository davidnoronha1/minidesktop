function normalizePosix(path: string): string {
  const parts = path.split("/");
  const out: string[] = [];
  for (const part of parts) {
    if (!part || part === ".") continue;
    if (part === "..") out.pop();
    else out.push(part);
  }
  return "/" + out.join("/");
}

/**
 * Resolves a Markdown image href to an absolute POSIX path suitable for `fs_open`.
 * Returns null for remote URLs (`http:`, `https:`) and inline `data:`/`blob:` URIs.
 */
export function resolveLocalImagePath(href: string, baseFilePath: string): string | null {
  let raw = href.trim();
  if (!raw) return null;
  if (/^(https?:|data:|blob:)/i.test(raw)) return null;
  if (/^[a-z][a-z0-9+.-]*:/i.test(raw) && !/^file:/i.test(raw)) return null;

  if (/^file:\/\//i.test(raw)) {
    raw = raw.replace(/^file:\/\//i, "");
  }
  // Strip query/fragment before looking up the file on disk.
  const cut = raw.search(/[?#]/);
  if (cut >= 0) raw = raw.slice(0, cut);
  if (!raw) return null;

  try {
    raw = decodeURIComponent(raw);
  } catch {
    // Keep raw string if it contains an invalid percent sequence.
  }

  if (raw.startsWith("~/")) {
    const homeMatch = /^(\/home\/[^/]+)/.exec(baseFilePath);
    if (!homeMatch) return null;
    return normalizePosix(`${homeMatch[1]}/${raw.slice(2)}`);
  }
  if (raw.startsWith("/")) {
    return normalizePosix(raw);
  }

  const slash = baseFilePath.lastIndexOf("/");
  const dir = slash >= 0 ? baseFilePath.slice(0, slash + 1) : "/";
  return normalizePosix(`${dir}${raw}`);
}
