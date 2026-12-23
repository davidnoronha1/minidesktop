// md-wallpaper: an image viewer with a wallpaper layout previewer.
// Views: start, grid (a folder or files), viewer (one image), wallpaper (layouts).

import "@md/ui/tokens.css";
import "@md/ui/base.css";
import "@md/ui/ui.css";
import "./md-wallpaper.css";

import { useEvent } from "@md/ui";
import { ensurePermission } from "@md/ui/storage";
import { render } from "preact";
import { useEffect, useLayoutEffect, useMemo, useRef, useState } from "preact/hooks";
import {
  droppedFolderItems,
  folderItem,
  inputFolderItems,
  listFolder,
  recentFolders,
  rememberFolder,
} from "./library.js";
import { IMAGE_EXTENSIONS, isImageName } from "/imageinfo.js";
import { AppHeader } from "./components/AppHeader";
import { StartView } from "./components/StartView";
import { ThumbGrid } from "./components/ThumbGrid";
import { ViewerView } from "./components/ViewerView";
import { WallpaperView } from "./components/WallpaperView";

const IMAGE_ACCEPT = { "image/*": IMAGE_EXTENSIONS.map((ext: string) => `.${ext}`) };
const NO_ITEMS: any[] = [];

function useListing(source: any, recursive: boolean) {
  const [scan, setScan] = useState<any>({ source: null, items: NO_ITEMS, error: "" });

  useEffect(() => {
    if (source?.kind !== "folder" || source.locked) return undefined;
    let live = true;
    listFolder(source.handle, { recursive }).then(
      (items: any[]) => live && setScan({ source, items, error: "" }),
      (err: any) =>
        live && setScan({ source, items: NO_ITEMS, error: `Could not read ${source.name}: ${err.message || err}` }),
    );
    return () => {
      live = false;
    };
  }, [source, recursive]);

  const inMemory = useMemo(
    () =>
      source?.kind === "tree"
        ? source.all.filter((item: any) => recursive || !item.relPath.includes("/"))
        : NO_ITEMS,
    [source, recursive],
  );

  if (!source) return { items: NO_ITEMS, status: "" };
  if (source.locked) {
    return {
      items: NO_ITEMS,
      status: `Permission to read ${source.name} was not kept. Click Reopen to grant it again.`,
    };
  }
  const scanned = source.kind === "tree" || scan.source === source;
  const items = source.kind === "tree" ? inMemory : scanned ? scan.items : NO_ITEMS;
  let status = "";
  if (!scanned) status = `Scanning ${source.name}…`;
  else if (scan.source === source && scan.error) status = scan.error;
  else if (items.length === 0) {
    status =
      source.kind === "folder" || source.folder
        ? `No images in ${source.name}${recursive ? " (including subfolders)" : ""}.`
        : "No images.";
  }
  return { items, status };
}

function App() {
  const [view, setView] = useState("start");
  const [source, setSource] = useState<any>(null);
  const [index, setIndex] = useState(-1);
  const [recursive, setRecursive] = useState(false);
  const [recents, setRecents] = useState<any[]>([]);
  const [message, setMessage] = useState("");
  const [dropHint, setDropHint] = useState(false);
  const dragDepth = useRef(0);
  const listing = useListing(source, recursive);
  const item = listing.items[index];

  const refreshRecents = async () => setRecents(await recentFolders().catch(() => []));

  const show = (name: string) => {
    setView(name);
    if (name !== "start") setMessage("");
  };
  const open = (next: any, name = "grid") => {
    setSource(next);
    setIndex(name === "viewer" ? 0 : -1);
    show(name);
  };
  const showImage = (i: number) => {
    if (i < 0 || i >= listing.items.length) return;
    setIndex(i);
    show("viewer");
  };

  async function useFolder(handle: FileSystemDirectoryHandle) {
    open({ kind: "folder", name: handle.name, handle });
    await rememberFolder(handle).catch(() => {});
    await refreshRecents();
  }

  function useFiles(handles: FileSystemHandle[]) {
    const images = handles.filter((h) => h.kind === "file" && isImageName(h.name)) as FileSystemFileHandle[];
    if (images.length === 0) {
      setMessage("No images there. md-wallpaper opens PNG, JPEG, GIF, WebP, BMP, AVIF, SVG and TIFF files.");
      return false;
    }
    const name = images.length === 1 ? images[0].name : `${images.length} images`;
    const all = images.map((h) => folderItem("", h.name, () => h.getFile()));
    open({ kind: "tree", name, folder: false, all }, "viewer");
    return true;
  }

  async function openFolderPicker() {
    try {
      await useFolder(await (window as any).showDirectoryPicker({ mode: "read" }));
    } catch (err: any) {
      if (err.name !== "AbortError")
        setMessage(`Could not open folder: ${err.message || err}. Try Choose folder… instead.`);
    }
  }

  async function openFilePicker() {
    try {
      useFiles(
        await (window as any).showOpenFilePicker({
          multiple: false,
          types: [{ description: "Images", accept: IMAGE_ACCEPT }],
        }),
      );
    } catch (err: any) {
      if (err.name !== "AbortError") setMessage(`Could not open file: ${err.message || err}`);
    }
  }

  async function useDroppedFolder(dirEntry: any) {
    try {
      open({ kind: "tree", name: dirEntry.name, folder: true, all: await droppedFolderItems(dirEntry) });
    } catch (err: any) {
      setMessage(`Could not read ${dirEntry.name}: ${err.message || err}`);
    }
  }

  function useInputFolder(fileList: FileList | null) {
    const files = [...(fileList || [])];
    if (files.length === 0) return;
    const name = (files[0].webkitRelativePath || "").split("/")[0] || "Folder";
    open({ kind: "tree", name, folder: true, all: inputFolderItems(files) });
  }

  async function openRecent(record: any, { ask = false } = {}) {
    if (await ensurePermission(record.handle, "read", ask)) await useFolder(record.handle);
    else open({ kind: "folder", name: record.name, handle: record.handle, record, locked: true });
  }

  async function handleDrop(dataTransfer: DataTransfer) {
    const dropped = [...(dataTransfer?.items || [])].filter((i) => i.kind === "file");
    const dirEntry = dropped.map((i) => i.webkitGetAsEntry?.()).find((e) => e?.isDirectory);
    if (dirEntry) return useDroppedFolder(dirEntry);
    const pending = dropped
      .filter((i: any) => i.getAsFileSystemHandle)
      .map((i: any) => i.getAsFileSystemHandle());
    const settled = await Promise.allSettled(pending);
    const handles = settled
      .filter((r): r is PromiseFulfilledResult<FileSystemHandle> => r.status === "fulfilled" && Boolean(r.value))
      .map((r) => r.value);
    if (handles.length === 0) return setMessage("Drop an image or a folder from your file manager.");
    const folder = handles.find((h) => h.kind === "directory");
    return folder ? useFolder(folder as FileSystemDirectoryHandle) : useFiles(handles);
  }

  const hasFiles = (e: DragEvent) =>
    Boolean(e.dataTransfer) && Array.from(e.dataTransfer!.types || []).includes("Files");
  useEvent(window, "dragenter", (e: DragEvent) => {
    if (!hasFiles(e)) return;
    e.preventDefault();
    dragDepth.current += 1;
    setDropHint(true);
  });
  useEvent(window, "dragover", (e: DragEvent) => {
    if (!hasFiles(e)) return;
    e.preventDefault();
    e.dataTransfer!.dropEffect = "copy";
  });
  useEvent(window, "dragleave", (e: DragEvent) => {
    if (!hasFiles(e)) return;
    dragDepth.current = Math.max(0, dragDepth.current - 1);
    if (dragDepth.current === 0) setDropHint(false);
  });
  useEvent(window, "drop", (e: DragEvent) => {
    if (!hasFiles(e)) return;
    e.preventDefault();
    dragDepth.current = 0;
    setDropHint(false);
    handleDrop(e.dataTransfer!);
  });

  const onLaunch = useRef<any>(null);
  onLaunch.current = (params: any) => params?.files?.length && useFiles(params.files);
  useLayoutEffect(() => {
    (window as any).launchQueue?.setConsumer((params: any) => onLaunch.current(params));
    refreshRecents();
  }, []);

  let title = source?.name ?? "md-wallpaper";
  let subtitle = source ? `${listing.items.length} image${listing.items.length === 1 ? "" : "s"}` : "";
  if (view === "wallpaper" && item) [title, subtitle] = ["Wallpaper layouts", item.name];
  else if (view === "viewer" && item) [title, subtitle] = [item.name, `${index + 1} / ${listing.items.length}`];

  return (
    <>
      <AppHeader
        title={title}
        subtitle={subtitle}
        view={view}
        showRecursive={view === "grid" && Boolean(source) && (source.kind === "folder" || source.folder)}
        recursive={recursive}
        onRecursive={setRecursive}
        recents={recents}
        onPickRecent={openRecent}
        pending={source?.locked ? source.record : null}
        onReopen={() => openRecent(source.record, { ask: true })}
        onOpenFile={openFilePicker}
        onOpenFolder={openFolderPicker}
      />
      <StartView
        active={view === "start"}
        recents={recents}
        status={view === "start" ? message : ""}
        onOpenFile={openFilePicker}
        onOpenFolder={openFolderPicker}
        onOpenRecent={(r: any) => openRecent(r, { ask: true })}
        onInputFolder={useInputFolder}
      />
      <div id="drop-hint" class="drop-hint" hidden={!dropHint}>
        Drop to open
      </div>
      <ThumbGrid
        visible={view === "grid"}
        items={listing.items}
        status={message || listing.status}
        onOpen={showImage}
      />
      <ViewerView
        active={view === "viewer"}
        item={item}
        hasPrev={index > 0}
        hasNext={index < listing.items.length - 1}
        onPrev={() => showImage(index - 1)}
        onNext={() => showImage(index + 1)}
        onBack={() => show("grid")}
        onLayouts={() => item && show("wallpaper")}
        onCropSaved={(handle: FileSystemFileHandle) => useFiles([handle]) && show("wallpaper")}
      />
      <WallpaperView
        active={view === "wallpaper"}
        item={item}
        onBack={() => show("viewer")}
        onPrev={() => showImage(index - 1)}
        onNext={() => showImage(index + 1)}
      />
    </>
  );
}

render(<App />, document.body);

if ("serviceWorker" in navigator) {
  navigator.serviceWorker
    .register("/sw.js")
    .catch((err) => console.error("md-wallpaper: service worker failed", err));
}
