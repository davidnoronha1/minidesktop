// md-wallpaper: an image viewer with a wallpaper layout previewer.
// Views: grid (a folder or files), viewer (one image), wallpaper (layouts).
// A front-end-only installed web app: no native side, nothing runs but this page.

import {
  droppedFolderItems,
  ensureReadPermission,
  inputFolderItems,
  listFolder,
  pickedFileItem,
  recentFolders,
  rememberFolder,
} from "./library.js";
import { createThumbGrid } from "./thumbs.js";
import { createViewer } from "./viewer.js";
import { closeWallpaper, initWallpaper, openWallpaper, wallpaperKey } from "./wallpaper.js";
import { formatBytes, IMAGE_EXTENSIONS, isImageName } from "./imageinfo.js";

const IMAGE_ACCEPT = { "image/*": IMAGE_EXTENSIONS.map((ext) => `.${ext}`) };

const $ = (id) => document.getElementById(id);

const state = {
  source: null, // { kind: "folder", handle } or { kind: "tree", all } ; both have name, items, folder, canRecurse
  recursive: false,
  view: "grid",
  index: -1,
  pendingRecent: null, // a remembered folder that still needs permission
};

function currentItem() {
  return state.source && state.source.items[state.index];
}

// --- Header and status ----------------------------------------------------------

function updateHeader() {
  const title = $("header-title");
  const sub = $("header-sub");
  const item = currentItem();
  if (state.view === "wallpaper" && item) {
    title.textContent = "Wallpaper layouts";
    sub.textContent = item.name;
  } else if (state.view === "viewer" && item) {
    title.textContent = item.name;
    sub.textContent = `${state.index + 1} / ${state.source.items.length}`;
  } else {
    title.textContent = state.source ? state.source.name : "md-wallpaper";
    const n = state.source ? state.source.items.length : 0;
    sub.textContent = state.source ? `${n} image${n === 1 ? "" : "s"}` : "";
  }
  $("recursive-wrap").hidden = !(state.source && state.source.canRecurse && state.view === "grid");
}

function setGridStatus(text) {
  const el = $("grid-status");
  el.textContent = text;
  el.hidden = !text;
}

function showView(name) {
  state.view = name;
  for (const v of ["start", "grid", "viewer", "wallpaper"]) $(`view-${v}`).hidden = v !== name;
  const opensHere = name === "start" || name === "grid";
  $("btn-open").hidden = !opensHere;
  $("btn-file").hidden = !opensHere;
  $("recent-wrap").hidden = name !== "grid";
  if (name !== "start") $("start-status").textContent = "";
  updateHeader();
}

/** Shows a message where the user is looking: the start page or the library. */
function say(text) {
  if (state.view === "start") $("start-status").textContent = text;
  else setGridStatus(text);
}

// --- Folder and file sources ----------------------------------------------------

async function refreshRecents() {
  const sel = $("recent-select");
  const rows = await recentFolders();
  sel.replaceChildren(
    ...rows.map((r) => {
      const opt = document.createElement("option");
      opt.value = String(r.id);
      opt.textContent = r.name;
      return opt;
    })
  );
  sel.hidden = rows.length === 0;
  sel._rows = rows;
  return rows;
}

async function loadSource() {
  const src = state.source;
  setGridStatus(`Scanning ${src.name}…`);
  try {
    if (src.handle) src.items = await listFolder(src.handle, { recursive: state.recursive });
    else src.items = src.all.filter((item) => state.recursive || !item.relPath.includes("/"));
  } catch (err) {
    setGridStatus(`Could not read ${src.name}: ${err.message || err}`);
    return;
  }
  if (state.source !== src) return; // another folder was picked meanwhile
  thumbs.setItems(src.items);
  setGridStatus(
    src.items.length === 0
      ? src.folder
        ? `No images in ${src.name}${state.recursive ? " (including subfolders)" : ""}.`
        : "No images."
      : ""
  );
  updateHeader();
}

/** A list of items already in memory: a folder read by the fallback, or files. */
function useTree(name, all, { folder }) {
  state.source = { kind: "tree", name, folder, canRecurse: folder, all, items: [] };
  state.pendingRecent = null;
  $("btn-reopen").hidden = true;
  showView("grid");
  loadSource();
}

async function useFolder(handle) {
  state.source = { kind: "folder", name: handle.name, handle, folder: true, canRecurse: true, items: [] };
  state.pendingRecent = null;
  $("btn-reopen").hidden = true;
  showView("grid");
  await rememberFolder(handle).catch(() => {});
  await refreshRecents();
  await loadSource();
}

async function openFolderPicker() {
  let handle;
  try {
    handle = await window.showDirectoryPicker({ mode: "read" });
  } catch (err) {
    if (err.name !== "AbortError") say(`Could not open folder: ${err.message || err}. Try Choose folder… instead.`);
    return;
  }
  await useFolder(handle);
}

/** Opens one image, read-only, in the viewer. Several dropped images become a short list. */
async function useFiles(handles) {
  const images = handles.filter((h) => h.kind === "file" && isImageName(h.name));
  if (images.length === 0) {
    say("No images there. md-wallpaper opens PNG, JPEG, GIF, WebP, BMP, AVIF and SVG files.");
    return;
  }
  const all = images.map(pickedFileItem);
  state.source = {
    kind: "tree",
    name: images.length === 1 ? images[0].name : `${images.length} images`,
    folder: false,
    canRecurse: false,
    all,
    items: all,
  };
  state.pendingRecent = null;
  $("btn-reopen").hidden = true;
  thumbs.setItems(all);
  showViewer(0);
}

async function openFilePicker() {
  let handles;
  try {
    handles = await window.showOpenFilePicker({
      multiple: false,
      types: [{ description: "Images", accept: IMAGE_ACCEPT }],
    });
  } catch (err) {
    if (err.name !== "AbortError") say(`Could not open file: ${err.message || err}`);
    return;
  }
  await useFiles(handles);
}

/**
 * Drop a folder (it becomes the library) or one or more images (they open in the
 * viewer). The handles are requested inside the drop event, as the browser requires.
 */
async function handleDrop(dataTransfer) {
  const items = [...((dataTransfer && dataTransfer.items) || [])].filter((item) => item.kind === "file");
  // Entries are taken synchronously, as the drop event requires; they stay readable afterwards.
  const entries = items.map((item) => (typeof item.webkitGetAsEntry === "function" ? item.webkitGetAsEntry() : null));
  const dirEntry = entries.find((e) => e && e.isDirectory);
  if (dirEntry) {
    await useDroppedFolder(dirEntry);
    return;
  }
  const pending = items.filter((item) => typeof item.getAsFileSystemHandle === "function").map((item) => item.getAsFileSystemHandle());
  const settled = await Promise.allSettled(pending);
  const handles = settled.filter((r) => r.status === "fulfilled" && r.value).map((r) => r.value);
  if (handles.length === 0) {
    say("Drop an image or a folder from your file manager.");
    return;
  }
  const folder = handles.find((h) => h.kind === "directory");
  if (folder) {
    await useFolder(folder);
    return;
  }
  await useFiles(handles);
}

/** A dropped folder, read through its entry: works where the folder picker refuses it. */
async function useDroppedFolder(dirEntry) {
  showView("grid");
  setGridStatus(`Reading ${dirEntry.name}…`);
  let all;
  try {
    all = await droppedFolderItems(dirEntry);
  } catch (err) {
    setGridStatus(`Could not read ${dirEntry.name}: ${err.message || err}`);
    return;
  }
  useTree(dirEntry.name, all, { folder: true });
}

/** The fallback folder button: an <input webkitdirectory>, read-only, not remembered. */
function useInputFolder(fileList) {
  const files = [...(fileList || [])];
  if (files.length === 0) return;
  const all = inputFolderItems(files);
  const name = (files[0].webkitRelativePath || "").split("/")[0] || "Folder";
  useTree(name, all, { folder: true });
}

/** Opens a remembered folder, or offers a one-click re-grant if permission lapsed. */
async function openRecent(record, { ask = false } = {}) {
  if (await ensureReadPermission(record.handle, { ask })) {
    state.pendingRecent = null;
    $("btn-reopen").hidden = true;
    await useFolder(record.handle);
    return;
  }
  state.pendingRecent = record;
  state.source = { kind: "folder", name: record.name, handle: record.handle, folder: true, canRecurse: true, items: [] };
  thumbs.setItems([]);
  showView("grid");
  $("btn-reopen").textContent = `Reopen ${record.name}`;
  $("btn-reopen").hidden = false;
  setGridStatus(`Permission to read ${record.name} was not kept. Click Reopen to grant it again.`);
}

/** Fills the start page with the remembered folders. */
async function refreshStartRecents() {
  const rows = await recentFolders().catch(() => []);
  const list = $("start-recent");
  list.replaceChildren(
    ...rows.map((r) => {
      const li = document.createElement("li");
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "btn recent-item";
      btn.textContent = r.name;
      btn.title = `Open ${r.name}`;
      btn.addEventListener("click", () => openRecent(r, { ask: true }));
      li.append(btn);
      return li;
    })
  );
  $("start-recent-wrap").hidden = rows.length === 0;
}

// --- Viewer and wallpaper views --------------------------------------------------

function showGrid() {
  closeWallpaper();
  showView("grid");
  if (state.source) {
    thumbs.setItems(state.source.items);
    setGridStatus(state.source.items.length === 0 ? "No images." : "");
  }
}

function showViewer(index) {
  const items = state.source ? state.source.items : [];
  if (index < 0 || index >= items.length) return;
  closeWallpaper();
  state.index = index;
  showView("viewer");
  $("viewer-error").hidden = true;
  const item = items[index];
  $("btn-prev").disabled = index <= 0;
  $("btn-next").disabled = index >= items.length - 1;
  viewer.show(item);
  $("viewer-info").textContent = [
    item.dims ? `${item.dims.width}×${item.dims.height}` : "",
    item.size ? formatBytes(item.size) : "",
  ]
    .filter(Boolean)
    .join(" · ");
}

function showWallpaper() {
  const item = currentItem();
  if (!item) return;
  showView("wallpaper");
  openWallpaper(item);
}

const viewer = createViewer({
  stage: $("viewer-stage"),
  img: $("viewer-img"),
  onLoaded: (info) => {
    const item = currentItem();
    if (!item) return;
    item.dims = { width: info.width, height: info.height, format: item.format };
    item.size = info.size;
    $("viewer-info").textContent = `${info.width}×${info.height} · ${formatBytes(info.size)}`;
    updateHeader();
  },
  onError: (err) => {
    const item = currentItem();
    $("viewer-error").textContent = `Cannot display ${item ? item.name : "this file"}: ${err.message || err}`;
    $("viewer-error").hidden = false;
  },
});

// --- Grid ------------------------------------------------------------------------

const thumbs = createThumbGrid({
  container: $("thumb-grid"),
  scroller: $("view-grid"),
  onOpen: (i) => showViewer(i),
  background: () => getComputedStyle(document.documentElement).getPropertyValue("--thumb-bg").trim() || "#1e1e2e",
});

// --- Copy buttons ----------------------------------------------------------------

async function copyFrom(targetId, btn) {
  const el = $(targetId);
  const text = el.textContent || "";
  let ok = false;
  if (navigator.clipboard && navigator.clipboard.writeText) {
    try {
      await navigator.clipboard.writeText(text);
      ok = true;
    } catch {}
  }
  if (!ok) {
    const range = document.createRange();
    range.selectNodeContents(el);
    const sel = window.getSelection();
    sel.removeAllRanges();
    sel.addRange(range);
    try {
      ok = document.execCommand("copy");
    } catch {}
  }
  const orig = btn.textContent;
  btn.textContent = ok ? "Copied" : "Selected";
  btn.classList.add("copied");
  setTimeout(() => {
    btn.textContent = orig;
    btn.classList.remove("copied");
  }, 1200);
}

// --- Wiring ----------------------------------------------------------------------

function bindEvents() {
  $("btn-open").addEventListener("click", openFolderPicker);
  $("btn-file").addEventListener("click", openFilePicker);
  $("start-file").addEventListener("click", openFilePicker);
  $("start-folder").addEventListener("click", openFolderPicker);
  $("btn-reopen").addEventListener("click", () => {
    if (state.pendingRecent) openRecent(state.pendingRecent, { ask: true });
  });
  $("recent-select").addEventListener("change", (e) => {
    const record = (e.target._rows || []).find((r) => String(r.id) === e.target.value);
    if (record) openRecent(record);
  });
  $("chk-recursive").addEventListener("change", (e) => {
    state.recursive = e.target.checked;
    if (state.source && state.source.canRecurse) loadSource();
  });
  $("start-choose").addEventListener("click", () => $("input-folder").click());
  $("input-folder").addEventListener("change", (e) => {
    useInputFolder(e.target.files);
    e.target.value = ""; // let the same folder be picked again
  });

  $("btn-to-grid").addEventListener("click", showGrid);
  $("btn-prev").addEventListener("click", () => showViewer(state.index - 1));
  $("btn-next").addEventListener("click", () => showViewer(state.index + 1));
  $("btn-fit").addEventListener("click", () => viewer.fit());
  $("btn-actual").addEventListener("click", () => viewer.actual());
  $("btn-zoom-in").addEventListener("click", () => viewer.zoomBy(1.25));
  $("btn-zoom-out").addEventListener("click", () => viewer.zoomBy(1 / 1.25));
  $("btn-to-wallpaper").addEventListener("click", showWallpaper);
  $("btn-wp-back").addEventListener("click", () => showViewer(state.index));

  window.addEventListener("keydown", (e) => {
    if (e.target && ["INPUT", "SELECT", "TEXTAREA"].includes(e.target.tagName)) return;
    if (e.ctrlKey || e.metaKey || e.altKey) return;
    if (state.view === "wallpaper") {
      if (e.key === "Escape" || e.key === "b") showViewer(state.index);
      else if (e.key === "ArrowLeft") showViewer(state.index - 1);
      else if (e.key === "ArrowRight") showViewer(state.index + 1);
      else wallpaperKey(e.key);
    } else if (state.view === "viewer") {
      if (e.key === "Escape") showGrid();
      else if (e.key === "ArrowLeft") showViewer(state.index - 1);
      else if (e.key === "ArrowRight") showViewer(state.index + 1);
      else if (e.key === "f") viewer.fit();
      else if (e.key === "1") viewer.actual();
      else if (e.key === "+" || e.key === "=") viewer.zoomBy(1.25);
      else if (e.key === "-") viewer.zoomBy(1 / 1.25);
      else if (e.key === "w") showWallpaper();
    }
  });
}

/** Drag and drop works on every view, so a file can be dropped while one is open. */
function bindDrop() {
  let depth = 0;
  const hint = $("drop-hint");
  const hasFiles = (e) => Boolean(e.dataTransfer) && Array.from(e.dataTransfer.types || []).includes("Files");
  window.addEventListener("dragenter", (e) => {
    if (!hasFiles(e)) return;
    e.preventDefault();
    depth += 1;
    hint.hidden = false;
  });
  window.addEventListener("dragover", (e) => {
    if (!hasFiles(e)) return;
    e.preventDefault();
    e.dataTransfer.dropEffect = "copy";
  });
  window.addEventListener("dragleave", (e) => {
    if (!hasFiles(e)) return;
    depth = Math.max(0, depth - 1);
    if (depth === 0) hint.hidden = true;
  });
  window.addEventListener("drop", (e) => {
    if (!hasFiles(e)) return;
    e.preventDefault();
    depth = 0;
    hint.hidden = true;
    handleDrop(e.dataTransfer);
  });
}

async function init() {
  initWallpaper({ copyFrom });
  bindEvents();
  bindDrop();
  showView("start");

  // The service worker caches every asset at install, so the app runs offline from the cache.
  if ("serviceWorker" in navigator) {
    navigator.serviceWorker.register("/sw.js").catch((err) => console.error("md-wallpaper: service worker failed", err));
  }

  // No files given: the start page, with recent folders one click away.
  await refreshStartRecents();
}

init();

// Files handed over by the OS (double-click, `md-wallpaper file.png`, "Open with"). Each launch
// is a file handle, never a path. A launch without files leaves the start page showing.
if ("launchQueue" in window) {
  window.launchQueue.setConsumer(async (params) => {
    const handles = (params && params.files) || [];
    if (handles.length === 0) return;
    await useFiles(handles);
  });
}
