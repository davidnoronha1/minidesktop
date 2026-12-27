import { useEffect, useMemo, useRef, useState } from "preact/hooks";
import type { DirEntry, Host } from "../../../launch/src/host";
import type { FileItemMeta } from "../../../launch/src/mode";
import { fileUrlOf, grantScope } from "../../../md-shared/ui/files";
import { formatSize } from "../../format";
import { FileIcon } from "../ModeIcons";
import { type PreviewHeaderInfo, PreviewShell } from "./PreviewHeader";
import styles from "./preview.module.css";

interface Props {
  meta: FileItemMeta;
  host: Host;
  /** True while the user is actively typing; preview stays frozen until typing pauses. */
  paused?: boolean;
  /** True right after typing finished (already debounced), so preview loads without extra wait. */
  immediate?: boolean;
  onOpen: () => void;
  /** Called if the initial `fs_preview` request fails (used by clipboard fallback). */
  onUnavailable?: () => void;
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
const NAV_DEBOUNCE_MS = 120;

function isMarkdown(name: string, preview: LoadedPreview): boolean {
  if (preview.mime === "text/markdown" || preview.language === "markdown") return true;
  return /\.(md|markdown|mdx)$/i.test(name);
}

function displayBadge(name: string, fallbackKind: string, preview: LoadedPreview | null): string {
  const kind = preview?.kind ?? fallbackKind;
  const mime = preview?.mime ?? "";
  const ext = name.includes(".") ? name.split(".").pop()?.toLowerCase() ?? "" : "";
  if (mime === "text/csv" || ext === "csv") return "csv";
  if (mime === "text/tab-separated-values" || ext === "tsv") return "tsv";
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

export function inferKindFromName(name: string, entryKind = "file"): string {
  if (entryKind === "directory") return "directory";
  const dot = name.lastIndexOf(".");
  const ext = dot > 0 ? name.slice(dot + 1).toLowerCase() : "";
  if (["png", "jpg", "jpeg", "gif", "webp", "svg", "bmp", "avif", "ico", "tif", "tiff"].includes(ext)) return "image";
  if (["mp4", "webm", "mkv", "mov", "avi", "m4v", "ogv"].includes(ext)) return "video";
  if (["mp3", "wav", "flac", "aac", "ogg", "m4a", "opus", "wma", "aiff"].includes(ext)) return "audio";
  if (ext === "pdf") return "pdf";
  if (["docx", "xlsx", "pptx", "odt", "ods", "odp", "doc", "xls", "ppt"].includes(ext)) return "office";
  if (["zip", "tar", "gz", "tgz", "bz2", "xz", "zst", "7z", "rar"].includes(ext)) return "archive";
  if (["txt", "md", "markdown", "mdx", "csv", "tsv", "log", "rst"].includes(ext)) return "text";
  if (["ts", "tsx", "js", "jsx", "mjs", "py", "rs", "zig", "zon", "go", "c", "h", "cpp", "cc", "json", "toml", "yaml", "yml", "html", "css", "sh", "sql", "lua", "rb", "java", "kt"].includes(ext)) return "code";
  return "binary";
}

function DirectoryPreview({ path, host, header }: { path: string; host: Host; header: PreviewHeaderInfo }) {
  const [state, setState] = useState<{ path: string; entries: DirEntry[]; error?: string } | null>(null);

  useEffect(() => {
    let cancelled = false;
    host("fs_list", { path })
      .then((res) => {
        if (cancelled) return;
        const sorted = [...(res.entries ?? [])].sort((a, b) => {
          const ad = a.kind === "directory" ? 0 : 1;
          const bd = b.kind === "directory" ? 0 : 1;
          if (ad !== bd) return ad - bd;
          return a.name.localeCompare(b.name);
        });
        setState({ path, entries: sorted });
      })
      .catch((e) => {
        if (!cancelled) setState({ path, entries: [], error: (e as Error).message || "Could not list directory" });
      });
    return () => { cancelled = true; };
  }, [path, host]);

  const current = state?.path === path ? state : null;
  const entries = current?.entries ?? [];
  const folderCount = entries.filter((e) => e.kind === "directory").length;
  const fileCount = entries.length - folderCount;
  const metaExtra = current && !current.error
    ? [
        `${entries.length} ${entries.length === 1 ? "item" : "items"}`,
        folderCount > 0 && fileCount > 0 ? `${folderCount} ${folderCount === 1 ? "folder" : "folders"}` : "",
      ].filter(Boolean)
    : undefined;

  const base = path.endsWith("/") ? path.slice(0, -1) : path;

  return (
    <PreviewShell header={{ ...header, size: 0 }} metaExtra={metaExtra} showBadge={false} compactMeta>
      {!current ? (
        <div class={styles.center}>Loading folder…</div>
      ) : current.error ? (
        <div class={styles.center}>{current.error}</div>
      ) : entries.length === 0 ? (
        <div class={styles.center}>Empty folder</div>
      ) : (
        <div class={styles.dirList}>
          {entries.map((entry) => {
            const fullPath = `${base}/${entry.name}`;
            const kind = inferKindFromName(entry.name, entry.kind);
            return (
              <button
                key={entry.name}
                type="button"
                class={styles.dirRow}
                onPointerDown={(e) => e.preventDefault()}
                onClick={() => void host("files.open", { path: fullPath }).then(() => window.close()).catch(() => {})}
                title={fullPath}
              >
                <FileIcon path={fullPath} kind={kind} name={entry.name} host={host} size={22} />
                <span class={styles.dirName}>{entry.name}</span>
                {entry.kind !== "directory" && (
                  <span class={styles.dirSize}>{formatSize(entry.size)}</span>
                )}
              </button>
            );
          })}
        </div>
      )}
    </PreviewShell>
  );
}

function ImagePreview({ url, name, header }: { url: string; name: string; header: PreviewHeaderInfo }) {
  const [loaded, setLoaded] = useState<{ url: string; dims: string } | null>(null);
  const dims = loaded?.url === url ? loaded.dims : "";

  return (
    <PreviewShell header={header} metaExtra={dims ? [dims] : undefined}>
      <div class={styles.imageWrap}>
        <img
          src={url}
          alt={name}
          onLoad={(e) => {
            const img = e.currentTarget;
            if (img.naturalWidth && img.naturalHeight) {
              setLoaded({ url, dims: `${img.naturalWidth}×${img.naturalHeight}` });
            }
          }}
        />
      </div>
    </PreviewShell>
  );
}

export function FilePreview({ meta, host, paused = false, immediate = false, onOpen, onUnavailable }: Props) {
  const [preview, setPreview] = useState<LoadedPreview | null>(null);
  const [error, setError] = useState("");
  const [updating, setUpdating] = useState(false);
  const activeTokenRef = useRef("");
  const loadedPathRef = useRef("");

  const grants = useMemo(() => grantScope(host), [host]);
  useEffect(() => () => {
    grants.dispose();
    activeTokenRef.current = "";
    loadedPathRef.current = "";
  }, [grants]);

  // Freeze while `paused` (user is typing). Otherwise debounce rapid navigation,
  // load both metadata and renderer chunk, then swap atomically with zero blank flash.
  useEffect(() => {
    if (paused) return;
    if (meta.fileKind === "directory") {
      setUpdating(false);
      setError("");
      return;
    }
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
        if (!grants.keep(res.token)) return;
        if (cancelled) {
          grants.release(res.token);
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
          grants.release(grantedToken);
          return;
        }

        const prevToken = activeTokenRef.current;
        activeTokenRef.current = grantedToken;
        loadedPathRef.current = meta.path;
        setPreview(loaded);
        setError("");
        setUpdating(false);
        if (prevToken && prevToken !== grantedToken) {
          grants.release(prevToken);
        }
      } catch (e) {
        grants.release(grantedToken);
        if (!cancelled) {
          if (!loadedPathRef.current && onUnavailable) {
            onUnavailable();
            return;
          }
          setError((e as Error).message || "Could not preview file");
          setUpdating(false);
        }
      }
    }, delay);

    return () => {
      cancelled = true;
      clearTimeout(timer);
    };
  }, [meta.path, meta.name, meta.mtimeMs, paused, immediate, host, grants, onUnavailable]);

  if (meta.fileKind === "directory") {
    return (
      <aside class={styles.pane} aria-label="Folder preview">
        <DirectoryPreview
          path={meta.path}
          host={host}
          header={{
            name: meta.name,
            path: meta.path,
            size: 0,
            mtimeMs: meta.mtimeMs,
            badge: "folder",
            updating: false,
            onOpen,
          }}
        />
      </aside>
    );
  }

  // Display metadata from the currently rendered preview while updating, so header & body stay in sync.
  const header: PreviewHeaderInfo = {
    name: preview?.name ?? meta.name,
    path: preview?.path ?? meta.path,
    size: preview?.size ?? meta.size,
    mtimeMs: preview?.mtimeMs ?? meta.mtimeMs,
    badge: displayBadge(preview?.name ?? meta.name, meta.fileKind, preview),
    updating: updating && !!preview,
    error: error && preview ? error : undefined,
    onOpen,
  };

  let inner: preact.ComponentChildren;
  if (error && !preview) {
    inner = <PreviewShell header={header}><div class={styles.center}>{error}</div></PreviewShell>;
  } else if (!preview) {
    inner = (
      <PreviewShell header={header}>
        <div class={styles.center}>{paused ? "Finish typing to preview…" : "Loading preview…"}</div>
      </PreviewShell>
    );
  } else if (preview.kind === "image") {
    inner = <ImagePreview url={preview.url} name={preview.name} header={header} />;
  } else if (preview.kind === "video") {
    const Video = rendererCache.video;
    inner = Video
      ? <Video url={preview.url} mime={preview.mime} header={header} />
      : <PreviewShell header={header}><div class={styles.center}>Loading…</div></PreviewShell>;
  } else if (preview.kind === "audio") {
    const Audio = rendererCache.audio;
    inner = Audio
      ? <Audio url={preview.url} mime={preview.mime} header={header} />
      : <PreviewShell header={header}><div class={styles.center}>Loading…</div></PreviewShell>;
  } else if (preview.kind === "pdf") {
    const Pdf = rendererCache.pdf;
    inner = Pdf
      ? <Pdf url={preview.url} size={preview.size} header={header} />
      : <PreviewShell header={header}><div class={styles.center}>Loading…</div></PreviewShell>;
  } else if (preview.kind === "office") {
    const Office = rendererCache.office;
    inner = Office
      ? <Office url={preview.url} name={preview.name} fallbackText={preview.text} header={header} />
      : <PreviewShell header={header}><div class={styles.center}>Loading…</div></PreviewShell>;
  } else if (isMarkdown(preview.name, preview)) {
    const Md = rendererCache.markdown;
    inner = Md
      ? <Md text={preview.text} size={preview.size} filePath={preview.path} host={host} header={header} />
      : <PreviewShell header={header}><div class={styles.center}>Loading…</div></PreviewShell>;
  } else {
    const Code = rendererCache.code;
    inner = Code
      ? <Code text={preview.text} language={preview.language} size={preview.size} kind={preview.kind} mime={preview.mime} header={header} />
      : <PreviewShell header={header}><div class={styles.center}>Loading…</div></PreviewShell>;
  }

  return (
    <aside class={styles.pane} aria-label="File preview">
      {inner}
    </aside>
  );
}
