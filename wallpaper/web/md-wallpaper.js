// md-wallpaper: an image viewer with a wallpaper layout previewer.
// Views: start, grid (a folder or files), viewer (one image), wallpaper (layouts).
// A front-end-only installed web app: no native side, nothing runs but this page.
// This file holds which images are open and which view shows; each view is a component.

import {
  droppedFolderItems,
  folderItem,
  inputFolderItems,
  listFolder,
  recentFolders,
  rememberFolder,
} from "./library.js";
import { IMAGE_EXTENSIONS, isImageName } from "./imageinfo.js";
import { ensurePermission } from "./ui/storage.js";
import { html, render, useEffect, useEvent, useLayoutEffect, useMemo, useRef, useState } from "./ui/index.js";
import { AppHeader } from "./components/AppHeader.js";
import { StartView } from "./components/StartView.js";
import { ThumbGrid } from "./components/ThumbGrid.js";
import { ViewerView } from "./components/ViewerView.js";
import { WallpaperView } from "./components/WallpaperView.js";

const IMAGE_ACCEPT = { "image/*": IMAGE_EXTENSIONS.map((ext) => `.${ext}`) };
const NO_ITEMS = [];

// A source is where the images come from:
// { kind: "folder", name, handle } is read from disk; { kind: "tree", name, all, folder } is in memory.

/** The images of `source`, and what to tell the user about them. */
function useListing(source, recursive) {
  const [scan, setScan] = useState({ source: null, items: NO_ITEMS, error: "" });

  useEffect(() => {
    if (source?.kind !== "folder" || source.locked) return undefined;
    let live = true;
    listFolder(source.handle, { recursive }).then(
      (items) => live && setScan({ source, items, error: "" }),
      (err) => live && setScan({ source, items: NO_ITEMS, error: `Could not read ${source.name}: ${err.message || err}` })
    );
    return () => {
      live = false;
    };
  }, [source, recursive]);

  const inMemory = useMemo(
    () => (source?.kind === "tree" ? source.all.filter((item) => recursive || !item.relPath.includes("/")) : NO_ITEMS),
    [source, recursive]
  );

  if (!source) return { items: NO_ITEMS, status: "" };
  if (source.locked) {
    return { items: NO_ITEMS, status: `Permission to read ${source.name} was not kept. Click Reopen to grant it again.` };
  }
  const scanned = source.kind === "tree" || scan.source === source;
  const items = source.kind === "tree" ? inMemory : scanned ? scan.items : NO_ITEMS;
  let status = "";
  if (!scanned) status = `Scanning ${source.name}…`;
  else if (scan.source === source && scan.error) status = scan.error;
  else if (items.length === 0) {
    status = source.kind === "folder" || source.folder
      ? `No images in ${source.name}${recursive ? " (including subfolders)" : ""}.`
      : "No images.";
  }
  return { items, status };
}

function App() {
  const [view, setView] = useState("start");
  const [source, setSource] = useState(null);
  const [index, setIndex] = useState(-1);
  const [recursive, setRecursive] = useState(false);
  const [recents, setRecents] = useState([]);
  const [message, setMessage] = useState(""); // an error from opening something
  const [dropHint, setDropHint] = useState(false);
  const dragDepth = useRef(0);
  const listing = useListing(source, recursive);
  const item = listing.items[index];

  const refreshRecents = async () => setRecents(await recentFolders().catch(() => []));

  const show = (name) => {
    setView(name);
    if (name !== "start") setMessage("");
  };
  const open = (next, name = "grid") => {
    setSource(next);
    setIndex(name === "viewer" ? 0 : -1);
    show(name);
  };
  const showImage = (i) => {
    if (i < 0 || i >= listing.items.length) return;
    setIndex(i);
    show("viewer");
  };

  async function useFolder(handle) {
    open({ kind: "folder", name: handle.name, handle });
    await rememberFolder(handle).catch(() => {});
    await refreshRecents();
  }

  /** Opens images, read-only, in the viewer. Several dropped images become a short list. */
  function useFiles(handles) {
    const images = handles.filter((h) => h.kind === "file" && isImageName(h.name));
    if (images.length === 0) {
      setMessage("No images there. md-wallpaper opens PNG, JPEG, GIF, WebP, BMP, AVIF, SVG and TIFF files.");
      return false;
    }
    const name = images.length === 1 ? images[0].name : `${images.length} images`;
    // The browser gives no path for these, so they count as images at the top of ~/Pictures.
    const all = images.map((h) => folderItem("", h.name, () => h.getFile()));
    open({ kind: "tree", name, folder: false, all }, "viewer");
    return true;
  }

  async function openFolderPicker() {
    try {
      await useFolder(await window.showDirectoryPicker({ mode: "read" }));
    } catch (err) {
      if (err.name !== "AbortError") setMessage(`Could not open folder: ${err.message || err}. Try Choose folder… instead.`);
    }
  }

  async function openFilePicker() {
    try {
      useFiles(await window.showOpenFilePicker({ multiple: false, types: [{ description: "Images", accept: IMAGE_ACCEPT }] }));
    } catch (err) {
      if (err.name !== "AbortError") setMessage(`Could not open file: ${err.message || err}`);
    }
  }

  /** A dropped folder, read through its entry: works where the folder picker refuses it. */
  async function useDroppedFolder(dirEntry) {
    try {
      open({ kind: "tree", name: dirEntry.name, folder: true, all: await droppedFolderItems(dirEntry) });
    } catch (err) {
      setMessage(`Could not read ${dirEntry.name}: ${err.message || err}`);
    }
  }

  /** The fallback folder button: an <input webkitdirectory>, read-only, not remembered. */
  function useInputFolder(fileList) {
    const files = [...(fileList || [])];
    if (files.length === 0) return;
    const name = (files[0].webkitRelativePath || "").split("/")[0] || "Folder";
    open({ kind: "tree", name, folder: true, all: inputFolderItems(files) });
  }

  /** Opens a remembered folder, or offers a one-click re-grant if permission lapsed. */
  async function openRecent(record, { ask = false } = {}) {
    if (await ensurePermission(record.handle, "read", ask)) await useFolder(record.handle);
    else open({ kind: "folder", name: record.name, handle: record.handle, record, locked: true });
  }

  /**
   * Drop a folder (it becomes the library) or one or more images (they open in the viewer). The
   * handles are requested inside the drop event, as the browser requires.
   */
  async function handleDrop(dataTransfer) {
    const dropped = [...(dataTransfer?.items || [])].filter((i) => i.kind === "file");
    // Entries are taken synchronously, as the drop event requires; they stay readable afterwards.
    const dirEntry = dropped.map((i) => i.webkitGetAsEntry?.()).find((e) => e?.isDirectory);
    if (dirEntry) return useDroppedFolder(dirEntry);
    const pending = dropped.filter((i) => i.getAsFileSystemHandle).map((i) => i.getAsFileSystemHandle());
    const settled = await Promise.allSettled(pending);
    const handles = settled.filter((r) => r.status === "fulfilled" && r.value).map((r) => r.value);
    if (handles.length === 0) return setMessage("Drop an image or a folder from your file manager.");
    const folder = handles.find((h) => h.kind === "directory");
    return folder ? useFolder(folder) : useFiles(handles);
  }

  // Drag and drop works on every view, so a file can be dropped while one is open.
  const hasFiles = (e) => Boolean(e.dataTransfer) && Array.from(e.dataTransfer.types || []).includes("Files");
  useEvent(window, "dragenter", (e) => {
    if (!hasFiles(e)) return;
    e.preventDefault();
    dragDepth.current += 1;
    setDropHint(true);
  });
  useEvent(window, "dragover", (e) => {
    if (!hasFiles(e)) return;
    e.preventDefault();
    e.dataTransfer.dropEffect = "copy";
  });
  useEvent(window, "dragleave", (e) => {
    if (!hasFiles(e)) return;
    dragDepth.current = Math.max(0, dragDepth.current - 1);
    if (dragDepth.current === 0) setDropHint(false);
  });
  useEvent(window, "drop", (e) => {
    if (!hasFiles(e)) return;
    e.preventDefault();
    dragDepth.current = 0;
    setDropHint(false);
    handleDrop(e.dataTransfer);
  });

  // Files handed over by the OS (double-click, `md-wallpaper file.png`, "Open with"). Each launch
  // is a file handle, never a path. A launch without files leaves the start page showing.
  const onLaunch = useRef(null);
  onLaunch.current = (params) => params?.files?.length && useFiles(params.files);
  useLayoutEffect(() => {
    window.launchQueue?.setConsumer((params) => onLaunch.current(params));
    refreshRecents();
  }, []);

  let title = source?.name ?? "md-wallpaper";
  let subtitle = source ? `${listing.items.length} image${listing.items.length === 1 ? "" : "s"}` : "";
  if (view === "wallpaper" && item) [title, subtitle] = ["Wallpaper layouts", item.name];
  else if (view === "viewer" && item) [title, subtitle] = [item.name, `${index + 1} / ${listing.items.length}`];

  return html`
    <${AppHeader} title=${title} subtitle=${subtitle} view=${view}
      showRecursive=${view === "grid" && Boolean(source) && (source.kind === "folder" || source.folder)}
      recursive=${recursive} onRecursive=${setRecursive}
      recents=${recents} onPickRecent=${openRecent}
      pending=${source?.locked ? source.record : null} onReopen=${() => openRecent(source.record, { ask: true })}
      onOpenFile=${openFilePicker} onOpenFolder=${openFolderPicker} />
    <${StartView} active=${view === "start"} recents=${recents} status=${view === "start" ? message : ""}
      onOpenFile=${openFilePicker} onOpenFolder=${openFolderPicker}
      onOpenRecent=${(r) => openRecent(r, { ask: true })} onInputFolder=${useInputFolder} />
    <div id="drop-hint" class="drop-hint" hidden=${!dropHint}>Drop to open</div>
    <${ThumbGrid} visible=${view === "grid"} items=${listing.items} status=${message || listing.status} onOpen=${showImage} />
    <${ViewerView} active=${view === "viewer"} item=${item} hasPrev=${index > 0} hasNext=${index < listing.items.length - 1}
      onPrev=${() => showImage(index - 1)} onNext=${() => showImage(index + 1)} onBack=${() => show("grid")}
      onLayouts=${() => item && show("wallpaper")}
      onCropSaved=${(handle) => useFiles([handle]) && show("wallpaper")} />
    <${WallpaperView} active=${view === "wallpaper"} item=${item} onBack=${() => show("viewer")}
      onPrev=${() => showImage(index - 1)} onNext=${() => showImage(index + 1)} />`;
}

render(html`<${App} />`, document.body);

// The service worker caches every asset at install, so the app runs offline from the cache.
if ("serviceWorker" in navigator) {
  navigator.serviceWorker.register("/sw.js").catch((err) => console.error("md-wallpaper: service worker failed", err));
}
