import { Clipboard } from "lucide-preact";
import { fileKindIcon } from "../../../ui/launch/ModeIcons";
import { defineMode, type Item, score } from "../mode";
import { compactDir } from "./files";

const imageTypes: Record<string, string> = {
  png: "image/png",
  jpeg: "image/jpeg",
  jpg: "image/jpeg",
  gif: "image/gif",
  webp: "image/webp",
  bmp: "image/bmp",
  tiff: "image/tiff",
};

const FILE_EXT_KIND: Record<string, string> = {
  mp4: "video", webm: "video", mkv: "video", mov: "video", avi: "video", m4v: "video", ogv: "video",
  mp3: "audio", wav: "audio", flac: "audio", aac: "audio", ogg: "audio", m4a: "audio", opus: "audio",
  png: "image", jpg: "image", jpeg: "image", gif: "image", webp: "image", svg: "image", bmp: "image",
  pdf: "pdf",
  zip: "archive", tar: "archive", gz: "archive", xz: "archive", zst: "archive", "7z": "archive",
  docx: "office", xlsx: "office", pptx: "office", odt: "office", ods: "office", odp: "office",
};

/** Parses a `text/uri-list` payload of local `file://` URIs into decoded filesystem paths, or null. */
export function parseFileUris(text: string): string[] | null {
  const paths: string[] = [];
  for (const raw of text.split("\n")) {
    const line = raw.trim();
    if (!line || line.startsWith("#")) continue;
    if (!line.startsWith("file://")) return null;
    try {
      const url = new URL(line);
      if (url.protocol !== "file:" || (url.hostname && url.hostname !== "localhost")) return null;
      const decoded = decodeURIComponent(url.pathname);
      if (!decoded.startsWith("/")) return null;
      paths.push(decoded);
    } catch {
      return null;
    }
  }
  return paths.length ? paths : null;
}

/** Parses either a `file://` URI list or a single-line plain absolute path (e.g. `/home/.../pic.png`). */
export function parseClipboardPaths(text: string): { paths: string[]; isUri: boolean } | null {
  const uris = parseFileUris(text);
  if (uris) return { paths: uris, isUri: true };
  const trimmed = text.trim();
  if (!trimmed || trimmed.includes("\n") || trimmed.includes("\0")) return null;
  if (!trimmed.startsWith("/") || trimmed.startsWith("//")) return null;
  if (!/^\/.+/.test(trimmed) || !trimmed.slice(1).includes("/") && !/\.[a-z0-9]{1,8}$/i.test(trimmed)) return null;
  if (/[:?<>|"]/.test(trimmed)) return null;
  return { paths: [trimmed], isUri: false };
}

function fileBaseName(path: string): string {
  const slash = path.lastIndexOf("/");
  return slash >= 0 ? path.slice(slash + 1) || path : path;
}

function iconKindForName(name: string): string {
  const dot = name.lastIndexOf(".");
  const ext = dot > 0 ? name.slice(dot + 1).toLowerCase() : "";
  return FILE_EXT_KIND[ext] ?? "file";
}

function status(title: string): Item[] {
  return [{ id: "status", title, score: score.fallback, actions: [] }];
}

export const clipboard = defineMode({
  id: "clipboard",
  name: "Clipboard history",
  icon: <Clipboard size={18} />,
  prefix: "@c ",
  activateOnPrefix: true,
  needs: ["clipboard.list", "clipboard.copy"],
  async results(query, { host }) {
    let history: string;
    try {
      history = await host("clipboard.list", {});
    } catch (error) {
      const missing = /FileNotFound|ProgramNotFound/.test(String(error));
      return status(missing ? "Install cliphist to use clipboard history" : "Could not read clipboard history");
    }
    const search = query.toLowerCase();
    const items: Item[] = [];
    for (const line of history.split("\n")) {
      const entry = /^(\d+)\t(.*)$/.exec(line);
      if (!entry) continue;
      const [, id, rawTitle] = entry;
      if (!rawTitle.toLowerCase().includes(search)) continue;
      const image = /^\[\[ binary data .* (\w+) \d+x\d+ \]\]$/.exec(rawTitle);
      const parsed = !image && !rawTitle.endsWith("…") ? parseClipboardPaths(rawTitle) : null;
      const candidate = parsed?.paths.length === 1 ? parsed.paths[0] : null;
      const candidateName = candidate ? fileBaseName(candidate) : "";
      const kind = candidateName ? iconKindForName(candidateName) : "file";
      const showAsFile = !!(candidate && (parsed?.isUri || kind !== "file"));
      items.push({
        id,
        title: showAsFile ? candidateName : (rawTitle || "Blank entry"),
        subtitle: showAsFile && candidate ? compactDir(candidate) : undefined,
        icon: showAsFile ? fileKindIcon(kind, candidateName, 20) : undefined,
        meta: { kind: "clipboard", id, mime: image ? imageTypes[image[1].toLowerCase()] : undefined },
        score: score.match(1),
        actions: [{ label: "Copy", run: () => host("clipboard.copy", { id }) }],
      });
    }
    return items.length ? items : status(query ? "No matching clipboard entries" : "Clipboard history is empty");
  },
});
