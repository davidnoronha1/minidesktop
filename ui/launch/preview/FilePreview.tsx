import { ExternalLink } from "lucide-preact";
import { useEffect, useRef, useState } from "preact/hooks";
import type { Host } from "../../../launch/src/host";
import type { FileItemMeta } from "../../../launch/src/mode";
import styles from "./preview.module.css";

interface Props {
  meta: FileItemMeta;
  host: Host;
  /** True while the user is actively typing; preview stays frozen until typing pauses. */
  paused?: boolean;
  /** True right after typing finished (already debounced), so preview loads without extra wait. */
  immediate?: boolean;
  onOpen: () => void;
}

interface LoadedPreview {
  path: string;
  name: string;
  size: number;
  mtimeMs: number;
  kind: string;
  mime: string;
  language: string;
  text: string;
  token: string;
  url: string;
}

type RendererMap = {
  code?: typeof import("./CodePreview").CodePreview;
  markdown?: typeof import("./MarkdownPreview").MarkdownPreview;
  audio?: typeof import("./AudioPreview").AudioPreview;
  video?: typeof import("./VideoPreview").VideoPreview;
  pdf?: typeof import("./PdfPreview").PdfPreview;
  office?: typeof import("./OfficePreview").OfficePreview;
};

const rendererCache: RendererMap = {};
import { fileUrlOf, formatSize } from "../../format";
const NAV_DEBOUNCE_MS = 120;

function formatDate(ms: number): string {
  if (!ms) return "";
  try {
    return new Date(ms).toLocaleDateString(undefined, { year: "numeric", month: "short", day: "numeric" });
  } catch {
    return "";
  }
}

function isMarkdown(name: string, preview: LoadedPreview): boolean {
  if (preview.mime === "text/markdown" || preview.language === "markdown") return true;
  return /\.(md|markdown|mdx)$/i.test(name);
}

function displayBadge(name: string, fallbackKind: string, preview: LoadedPreview | null): string {
  const kind = preview?.kind ?? fallbackKind;
  const ext = name.includes(".") ? name.split(".").pop()?.toLowerCase() ?? "" : "";
  if (kind === "office" && ext) return ext;
  if (ext === "md" || ext === "markdown" || ext === "mdx") return "markdown";
  if (kind === "code" && preview?.language && preview.language !== "plaintext") return preview.language;
  return kind || "file";
}

async function ensureRenderer(name: string, loaded: LoadedPreview): Promise<void> {
  if (loaded.kind === "video" && !rendererCache.video) {
    rendererCache.video = (await import("./VideoPreview")).VideoPreview;
  } else if (loaded.kind === "audio" && !rendererCache.audio) {
    rendererCache.audio = (await import("./AudioPreview")).AudioPreview;
  } else if (loaded.kind === "pdf" && !rendererCache.pdf) {
    rendererCache.pdf = (await import("./PdfPreview")).PdfPreview;
  } else if (loaded.kind === "office" && !rendererCache.office) {
    rendererCache.office = (await import("./OfficePreview")).OfficePreview;
  } else if (isMarkdown(name, loaded) && !rendererCache.markdown) {
    rendererCache.markdown = (await import("./MarkdownPreview")).MarkdownPreview;
  } else if (
    (loaded.kind === "code" || loaded.kind === "text" || loaded.kind === "archive" || loaded.kind === "binary") &&
    !rendererCache.code
  ) {
    rendererCache.code = (await import("./CodePreview")).CodePreview;
  }
}

export function FilePreview({ meta, host, paused = false, immediate = false, onOpen }: Props) {
  const [preview, setPreview] = useState<LoadedPreview | null>(null);
  const [error, setError] = useState("");
  const [updating, setUpdating] = useState(false);
  const activeTokenRef = useRef("");
  const loadedPathRef = useRef("");

  // Revoke the currently displayed grant token only when the whole preview pane unmounts.
  useEffect(() => {
    return () => {
      if (activeTokenRef.current) {
        void host("fs_revoke", { token: activeTokenRef.current }).catch(() => {});
        activeTokenRef.current = "";
      }
    };
  }, [host]);

  // Freeze while `paused` (user is typing). Otherwise debounce rapid navigation,
  // load both metadata and renderer chunk, then swap atomically with zero blank flash.
  useEffect(() => {
    if (paused) return;
    if (loadedPathRef.current === meta.path) {
      setUpdating(false);
      return;
    }

    let cancelled = false;
    setUpdating(true);
    setError("");
    const delay = immediate ? 0 : NAV_DEBOUNCE_MS;

    const timer = setTimeout(async () => {
      let grantedToken = "";
      try {
        const res = await host("fs_preview", { path: meta.path });
        if (cancelled) {
          if (res.token) void host("fs_revoke", { token: res.token }).catch(() => {});
          return;
        }
        grantedToken = res.token;
        const loaded: LoadedPreview = {
          ...res,
          name: meta.name,
          mtimeMs: meta.mtimeMs,
          url: fileUrlOf(res.token),
        };
        await ensureRenderer(meta.name, loaded);
        if (cancelled) {
          if (grantedToken) void host("fs_revoke", { token: grantedToken }).catch(() => {});
          return;
        }

        const prevToken = activeTokenRef.current;
        activeTokenRef.current = grantedToken;
        loadedPathRef.current = meta.path;
        setPreview(loaded);
        setError("");
        setUpdating(false);
        if (prevToken && prevToken !== grantedToken) {
          void host("fs_revoke", { token: prevToken }).catch(() => {});
        }
      } catch (e) {
        if (grantedToken) void host("fs_revoke", { token: grantedToken }).catch(() => {});
        if (!cancelled) {
          setError((e as Error).message || "Could not preview file");
          setUpdating(false);
        }
      }
    }, delay);

    return () => {
      cancelled = true;
      clearTimeout(timer);
    };
  }, [meta.path, meta.name, meta.mtimeMs, paused, immediate, host]);

  // Display metadata from the currently rendered preview while updating, so header & body stay in sync.
  const shownName = preview?.name ?? meta.name;
  const shownPath = preview?.path ?? meta.path;
  const shownSize = preview?.size ?? meta.size;
  const shownMtime = preview?.mtimeMs ?? meta.mtimeMs;
  const badge = displayBadge(shownName, meta.fileKind, preview);
  const subParts = [formatSize(shownSize), formatDate(shownMtime)].filter(Boolean);
  if (updating && preview) subParts.push("Updating…");
  const sub = subParts.join(" · ");

  let content: preact.ComponentChildren;
  if (error && !preview) {
    content = <div class={styles.center}>{error}</div>;
  } else if (!preview) {
    content = <div class={styles.center}>{paused ? "Finish typing to preview…" : "Loading preview…"}</div>;
  } else if (preview.kind === "image") {
    content = (
      <div class={styles.imageWrap}>
        <img src={preview.url} alt={preview.name} />
      </div>
    );
  } else if (preview.kind === "video") {
    const Video = rendererCache.video;
    content = Video ? <Video url={preview.url} mime={preview.mime} /> : null;
  } else if (preview.kind === "audio") {
    const Audio = rendererCache.audio;
    content = Audio ? <Audio url={preview.url} mime={preview.mime} /> : null;
  } else if (preview.kind === "pdf") {
    const Pdf = rendererCache.pdf;
    content = Pdf ? <Pdf url={preview.url} size={preview.size} /> : null;
  } else if (preview.kind === "office") {
    const Office = rendererCache.office;
    content = Office ? <Office url={preview.url} name={preview.name} fallbackText={preview.text} /> : null;
  } else if (isMarkdown(preview.name, preview)) {
    const Md = rendererCache.markdown;
    content = Md ? <Md text={preview.text} size={preview.size} filePath={preview.path} host={host} /> : null;
  } else {
    const Code = rendererCache.code;
    content = Code
      ? <Code text={preview.text} language={preview.language} size={preview.size} kind={preview.kind} mime={preview.mime} />
      : null;
  }

  return (
    <aside class={styles.pane} aria-label="File preview">
      <div class={styles.header}>
        <div class={styles.titleGroup}>
          <div class={styles.fileName} title={shownPath}>{shownName}</div>
          <div class={styles.meta} title={shownPath}>{sub}</div>
        </div>
        <span class={styles.badge}>{badge}</span>
        <button
          type="button"
          class={styles.toolBtn}
          onPointerDown={(e) => e.preventDefault()}
          onClick={onOpen}
          title="Open with default app (Enter)"
        >
          <ExternalLink size={12} /> Open
        </button>
      </div>
      <div class={styles.body} data-updating={updating && preview ? "true" : undefined}>
        {content}
      </div>
      {error && preview && <div class={styles.notice}>{error}</div>}
    </aside>
  );
}
