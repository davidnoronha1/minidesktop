import { signal } from "@aerogel/ui/signals";
import {
  AppWindow,
  Calculator,
  File,
  FileArchive,
  FileCode2,
  FileSpreadsheet,
  FileText,
  Film,
  Globe,
  Image,
  Music,
  Presentation,
  Search,
  Sparkles,
} from "lucide-preact";
import { useLayoutEffect } from "preact/hooks";
import type { Host } from "../../launch/src/host";

export const modeIcons = {
  ai: <Sparkles />,
  apps: <AppWindow />,
  bangs: <Globe />,
  files: <FileText />,
  math: <Calculator />,
  web: <Search />,
};

export function fileKindIcon(kind: string, name: string) {
  const ext = name.split(".").pop()?.toLowerCase() ?? "";
  if (kind === "video") return <Film />;
  if (kind === "audio") return <Music />;
  if (kind === "image") return <Image />;
  if (kind === "code") return <FileCode2 />;
  if (kind === "archive") return <FileArchive />;
  if (kind === "office") {
    if (ext === "xlsx" || ext === "xls" || ext === "ods") return <FileSpreadsheet />;
    if (ext === "pptx" || ext === "ppt" || ext === "odp") return <Presentation />;
    return <FileText />;
  }
  if (kind === "pdf" || kind === "text") return <FileText />;
  return <File />;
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
