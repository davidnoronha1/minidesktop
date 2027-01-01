import { signal } from "@aerogel/ui/signals";
import {
  AppWindow,
  Calculator,
  File,
  FileArchive,
  FileBracesCorner,
  FileCodeCorner,
  FileCog,
  FileDatabase,
  FileDiff,
  FileImage,
  FileKey,
  FileLock,
  FileMusic,
  FileSpreadsheet,
  FileTerminal,
  FileText,
  FileType,
  FileVideoCamera,
  Folder,
  FolderCode,
  FolderCog,
  FolderDown,
  Globe,
  Layers,
  PanelTop,
  Presentation,
  Search,
  Sparkles,
  Zap,
} from "lucide-preact";
import { useLayoutEffect } from "preact/hooks";
import type { Host } from "../../launch/src/host";

export const modeIcons = {
  actions: <Zap />,
  ai: <Sparkles />,
  apps: <AppWindow />,
  bangs: <Globe />,
  files: <FileText />,
  math: <Calculator />,
  tabs: <PanelTop />,
  web: <Search />,
  windows: <Layers />,
};

type IconComp = typeof FileText;

interface IconSpec {
  Icon: IconComp;
  color: string;
  fill?: boolean;
}

const FOLDER_SPECS: Record<string, IconSpec> = {
  downloads: { Icon: FolderDown, color: "#34d399", fill: true },
  documents: { Icon: Folder, color: "#60a5fa", fill: true },
  desktop: { Icon: Folder, color: "#818cf8", fill: true },
  pictures: { Icon: Folder, color: "#c084fc", fill: true },
  photos: { Icon: Folder, color: "#c084fc", fill: true },
  music: { Icon: Folder, color: "#2dd4bf", fill: true },
  videos: { Icon: Folder, color: "#f472b6", fill: true },
  projects: { Icon: FolderCode, color: "#7aa2f7", fill: true },
  src: { Icon: FolderCode, color: "#7aa2f7", fill: true },
  config: { Icon: FolderCog, color: "#94a3b8", fill: true },
};

const EXT_SPECS: Record<string, IconSpec> = {
  // TypeScript / JavaScript
  ts: { Icon: FileCodeCorner, color: "#60a5fa" },
  mts: { Icon: FileCodeCorner, color: "#60a5fa" },
  tsx: { Icon: FileCodeCorner, color: "#38bdf8" },
  js: { Icon: FileCodeCorner, color: "#facc15" },
  mjs: { Icon: FileCodeCorner, color: "#facc15" },
  cjs: { Icon: FileCodeCorner, color: "#facc15" },
  jsx: { Icon: FileCodeCorner, color: "#38bdf8" },
  // Systems & compiled languages
  zig: { Icon: FileCodeCorner, color: "#f59e0b" },
  zon: { Icon: FileBracesCorner, color: "#f59e0b" },
  rs: { Icon: FileCodeCorner, color: "#fb923c" },
  go: { Icon: FileCodeCorner, color: "#22d3ee" },
  c: { Icon: FileCodeCorner, color: "#93c5fd" },
  h: { Icon: FileCodeCorner, color: "#a78bfa" },
  cc: { Icon: FileCodeCorner, color: "#60a5fa" },
  cpp: { Icon: FileCodeCorner, color: "#60a5fa" },
  hpp: { Icon: FileCodeCorner, color: "#a78bfa" },
  java: { Icon: FileCodeCorner, color: "#f87171" },
  kt: { Icon: FileCodeCorner, color: "#c084fc" },
  // Scripting
  py: { Icon: FileCodeCorner, color: "#fbbf24" },
  rb: { Icon: FileCodeCorner, color: "#fb7185" },
  php: { Icon: FileCodeCorner, color: "#a78bfa" },
  lua: { Icon: FileCodeCorner, color: "#818cf8" },
  sh: { Icon: FileTerminal, color: "#4ade80" },
  bash: { Icon: FileTerminal, color: "#4ade80" },
  zsh: { Icon: FileTerminal, color: "#4ade80" },
  fish: { Icon: FileTerminal, color: "#4ade80" },
  // Web & data
  html: { Icon: FileCodeCorner, color: "#fb923c" },
  htm: { Icon: FileCodeCorner, color: "#fb923c" },
  css: { Icon: FileCodeCorner, color: "#38bdf8" },
  scss: { Icon: FileCodeCorner, color: "#f472b6" },
  json: { Icon: FileBracesCorner, color: "#facc15" },
  jsonc: { Icon: FileBracesCorner, color: "#facc15" },
  yaml: { Icon: FileCog, color: "#fb7185" },
  yml: { Icon: FileCog, color: "#fb7185" },
  toml: { Icon: FileCog, color: "#f59e0b" },
  xml: { Icon: FileCodeCorner, color: "#fb923c" },
  kdl: { Icon: FileCog, color: "#c084fc" },
  ini: { Icon: FileCog, color: "#94a3b8" },
  conf: { Icon: FileCog, color: "#94a3b8" },
  cfg: { Icon: FileCog, color: "#94a3b8" },
  sql: { Icon: FileDatabase, color: "#38bdf8" },
  sqlite: { Icon: FileDatabase, color: "#38bdf8" },
  db: { Icon: FileDatabase, color: "#38bdf8" },
  diff: { Icon: FileDiff, color: "#4ade80" },
  patch: { Icon: FileDiff, color: "#4ade80" },
  lock: { Icon: FileLock, color: "#94a3b8" },
  pem: { Icon: FileKey, color: "#fbbf24" },
  key: { Icon: FileKey, color: "#fbbf24" },
  // Docs & Office
  md: { Icon: FileText, color: "#93c5fd" },
  markdown: { Icon: FileText, color: "#93c5fd" },
  mdx: { Icon: FileText, color: "#818cf8" },
  pdf: { Icon: FileText, color: "#f87171" },
  csv: { Icon: FileSpreadsheet, color: "#34d399" },
  tsv: { Icon: FileSpreadsheet, color: "#34d399" },
  txt: { Icon: FileText, color: "#b5b5cb" },
  log: { Icon: FileText, color: "#94a3b8" },
  docx: { Icon: FileText, color: "#60a5fa" },
  doc: { Icon: FileText, color: "#60a5fa" },
  odt: { Icon: FileText, color: "#60a5fa" },
  xlsx: { Icon: FileSpreadsheet, color: "#4ade80" },
  xls: { Icon: FileSpreadsheet, color: "#4ade80" },
  ods: { Icon: FileSpreadsheet, color: "#4ade80" },
  pptx: { Icon: Presentation, color: "#fb923c" },
  ppt: { Icon: Presentation, color: "#fb923c" },
  odp: { Icon: Presentation, color: "#fb923c" },
  // Fonts
  ttf: { Icon: FileType, color: "#e879f9" },
  otf: { Icon: FileType, color: "#e879f9" },
  woff: { Icon: FileType, color: "#e879f9" },
  woff2: { Icon: FileType, color: "#e879f9" },
};

function specFor(kind: string, name: string): IconSpec {
  if (kind === "directory") {
    return FOLDER_SPECS[name.toLowerCase()] ?? { Icon: Folder, color: "#eab308", fill: true };
  }
  const dot = name.lastIndexOf(".");
  const ext = dot > 0 ? name.slice(dot + 1).toLowerCase() : "";
  if (ext && EXT_SPECS[ext]) return EXT_SPECS[ext];
  if (kind === "video") return { Icon: FileVideoCamera, color: "#f472b6" };
  if (kind === "audio") return { Icon: FileMusic, color: "#2dd4bf" };
  if (kind === "image") return { Icon: FileImage, color: "#c084fc" };
  if (kind === "code") return { Icon: FileCodeCorner, color: "#60a5fa" };
  if (kind === "archive") return { Icon: FileArchive, color: "#fbbf24" };
  if (kind === "pdf") return { Icon: FileText, color: "#f87171" };
  if (kind === "office") {
    if (ext === "xlsx" || ext === "xls" || ext === "ods") return { Icon: FileSpreadsheet, color: "#4ade80" };
    if (ext === "pptx" || ext === "ppt" || ext === "odp") return { Icon: Presentation, color: "#fb923c" };
    return { Icon: FileText, color: "#60a5fa" };
  }
  if (kind === "text") return { Icon: FileText, color: "#b5b5cb" };
  return { Icon: File, color: "#8a8ea8" };
}

export function fileKindIcon(kind: string, name: string, size = 24) {
  const { Icon, color, fill } = specFor(kind, name);
  const iconPx = Math.round(size * 0.84);
  return (
    <span
      aria-hidden="true"
      style={{
        display: "inline-flex",
        alignItems: "center",
        justifyContent: "center",
        width: `${size}px`,
        height: `${size}px`,
        color,
        flex: "none",
      }}
    >
      <Icon
        size={iconPx}
        strokeWidth={1.75}
        fill={fill ? `color-mix(in srgb, ${color} 26%, transparent)` : "none"}
      />
    </span>
  );
}

/** By application; undefined until asked for, null without one. */
const icons = signal<Record<string, string | null>>({});
let wanted: string[] = [];

/** Asks for the icons of all rows drawn together in one call. */
function wantIcon(id: string, host: Host<"apps.icons">) {
  if (id in icons.peek() || wanted.includes(id)) return;
  if (wanted.push(id) > 1) return;
  // Batch this render's rows without waiting for a paint and a timer.
  queueMicrotask(async () => {
    const ids = wanted;
    wanted = [];
    const found = await host("apps.icons", { ids }).catch(() => ({}) as Record<string, string>);
    icons.value = { ...icons.peek(), ...Object.fromEntries(ids.map((id) => [id, found[id] ?? null])) };
  });
}

export function AppIcon({ id, host }: { id: string; host: Host<"apps.icons"> }) {
  useLayoutEffect(() => wantIcon(id, host), [id]);
  const url = icons.value[id];
  if (url === undefined) return null;
  return url ? <img src={url} alt="" /> : <AppWindow />;
}

/** By window `appId`; undefined until asked for, null without one. */
const windowIcons = signal<Record<string, string | null>>({});
let wantedWindowIcons: string[] = [];

function wantWindowIcon(appId: string, host: Host<"windows.icons">) {
  if (appId in windowIcons.peek() || wantedWindowIcons.includes(appId)) return;
  if (wantedWindowIcons.push(appId) > 1) return;
  queueMicrotask(async () => {
    const ids = wantedWindowIcons;
    wantedWindowIcons = [];
    const found = await host("windows.icons", { ids }).catch(() => ({}) as Record<string, string>);
    windowIcons.value = { ...windowIcons.peek(), ...Object.fromEntries(ids.map((id) => [id, found[id] ?? null])) };
  });
}

export function WindowIcon({ appId, host }: { appId: string; host: Host<"windows.icons"> }) {
  useLayoutEffect(() => wantWindowIcon(appId, host), [appId]);
  const url = windowIcons.value[appId];
  if (url === undefined) return null;
  return url ? <img src={url} alt="" /> : <Layers />;
}

/** Cached freedesktop thumbnails keyed by absolute path; undefined until checked, null if none. */
const thumbs = signal<Record<string, string | null>>({});
let wantedThumbs: string[] = [];

function wantThumb(path: string, host: Host<"files.thumbs">) {
  if (path in thumbs.peek() || wantedThumbs.includes(path)) return;
  if (wantedThumbs.push(path) > 1) return;
  queueMicrotask(async () => {
    const paths = wantedThumbs;
    wantedThumbs = [];
    const found = await host("files.thumbs", { paths }).catch(() => ({}) as Record<string, string>);
    thumbs.value = { ...thumbs.peek(), ...Object.fromEntries(paths.map((p) => [p, found[p] ?? null])) };
  });
}

export function FileIcon({
  path,
  kind,
  name,
  host,
  size = 26,
}: {
  path: string;
  kind: string;
  name: string;
  host: Host<"files.thumbs">;
  size?: number;
}) {
  useLayoutEffect(() => {
    if (kind !== "directory") wantThumb(path, host);
  }, [path, kind, host]);

  const thumb = kind !== "directory" ? thumbs.value[path] : null;
  if (thumb) {
    return (
      <img
        src={thumb}
        alt=""
        style={{
          width: `${size}px`,
          height: `${size}px`,
          borderRadius: `${Math.round(size * 0.22)}px`,
          objectFit: "cover",
          flex: "none",
          boxShadow: "inset 0 0 0 1px rgba(255,255,255,0.14)",
        }}
      />
    );
  }
  return fileKindIcon(kind, name, size);
}
