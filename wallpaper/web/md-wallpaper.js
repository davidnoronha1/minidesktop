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
import { WallpaperView, closeWallpaper, initWallpaper, openWallpaper, screenResolution, wallpaperKey } from "./wallpaper.js";
import { formatBytes, IMAGE_EXTENSIONS, isImageName } from "./imageinfo.js";
import { Button, TitleBar, html, render } from "./ui/index.js";

const IMAGE_ACCEPT = { "image/*": IMAGE_EXTENSIONS.map((ext) => `.${ext}`) };

const $ = (id) => document.getElementById(id);

// Created once the page is rendered; both manage the DOM inside their own element.
let viewer;
let thumbs;

const state = {
  source: null, // { kind: "folder", handle } or { kind: "tree", all } ; both have name, items, folder, canRecurse
  recursive: false,
  view: "start",
  index: -1,
  pendingRecent: null, // a remembered folder that still needs permission
  recents: [], // remembered folders, newest first
  startStatus: "",
  gridStatus: "",
  viewerInfo: "",
  viewerError: "",
  zoomPercent: 100,
  crop: null, // the framed region in image pixels while cropping
  dropHint: false,
};

function currentItem() {
  return state.source && state.source.items[state.index];
}

// --- Status and views -----------------------------------------------------------

function setGridStatus(text) {
  state.gridStatus = text;
  renderUI();
}

function showView(name) {
  state.view = name;
  if (name !== "start") state.startStatus = "";
  renderUI();
}

/** Shows a message where the user is looking: the start page or the library. */
function say(text) {
  if (state.view === "start") {
    state.startStatus = text;
    renderUI();
  } else setGridStatus(text);
}

// --- Folder and file sources ----------------------------------------------------

async function refreshRecents() {
  state.recents = await recentFolders().catch(() => []);
  renderUI();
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
  renderUI();
}

/** A list of items already in memory: a folder read by the fallback, or files. */
function useTree(name, all, { folder }) {
  state.source = { kind: "tree", name, folder, canRecurse: folder, all, items: [] };
  state.pendingRecent = null;
  showView("grid");
  loadSource();
}

async function useFolder(handle) {
  state.source = { kind: "folder", name: handle.name, handle, folder: true, canRecurse: true, items: [] };
  state.pendingRecent = null;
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
    await useFolder(record.handle);
    return;
  }
  state.pendingRecent = record;
  state.source = { kind: "folder", name: record.name, handle: record.handle, folder: true, canRecurse: true, items: [] };
  thumbs.setItems([]);
  showView("grid");
  setGridStatus(`Permission to read ${record.name} was not kept. Click Reopen to grant it again.`);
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
  const item = items[index];
  state.viewerError = "";
  state.crop = null;
  state.viewerInfo = [
    item.dims ? `${item.dims.width}×${item.dims.height}` : "",
    item.size ? formatBytes(item.size) : "",
  ]
    .filter(Boolean)
    .join(" · ");
  showView("viewer");
  viewer.show(item);
}

function toggleCrop() {
  if (state.crop) {
    viewer.setCrop(null);
    return;
  }
  const screenSize = screenResolution();
  viewer.setCrop(screenSize.w / screenSize.h);
}

function toggleFullscreen() {
  if (document.fullscreenElement) document.exitFullscreen();
  else $("viewer-stage").requestFullscreen();
}

/** Saves the framed region at screen size as a new PNG, then shows its wallpaper layouts. */
async function saveCrop() {
  const item = currentItem();
  const rect = viewer.cropRect();
  if (!item || !rect) return;
  const { w, h } = screenResolution();
  try {
    // The picker comes first: it needs the click that is still fresh.
    const handle = await window.showSaveFilePicker({
      suggestedName: `${item.name.replace(/\.[^.]*$/, "")}-crop-${w}x${h}.png`,
      startIn: "pictures",
      types: [{ description: "PNG image", accept: { "image/png": [".png"] } }],
    });
    const bitmap = await createImageBitmap(await item.getFile(), { imageOrientation: "from-image" });
    const canvas = new OffscreenCanvas(w, h);
    const ctx = canvas.getContext("2d");
    ctx.imageSmoothingQuality = "high";
    ctx.drawImage(bitmap, rect.sx, rect.sy, rect.sw, rect.sh, 0, 0, w, h);
    bitmap.close();
    const writable = await handle.createWritable();
    await writable.write(await canvas.convertToBlob({ type: "image/png" }));
    await writable.close();
    await useFiles([handle]);
    showWallpaper();
  } catch (err) {
    if (err.name === "AbortError") return;
    state.viewerError = `Could not save the crop: ${err.message || err}`;
    renderUI();
  }
}

/** What a crop keeps, and how much it has to be enlarged to fill the screen. */
function cropLabel() {
  const { w } = screenResolution();
  const { sw, sh } = state.crop;
  const up = w / sw;
  return `keeps ${Math.round(sw)}×${Math.round(sh)} px${up > 1.01 ? `, ${up.toFixed(1)}× upscale` : ""}`;
}

function showWallpaper() {
  const item = currentItem();
  if (!item) return;
  showView("wallpaper");
  openWallpaper(item);
}

// --- Components ------------------------------------------------------------------

function header() {
  const item = currentItem();
  if (state.view === "wallpaper" && item) return { title: "Wallpaper layouts", sub: item.name };
  if (state.view === "viewer" && item) return { title: item.name, sub: `${state.index + 1} / ${state.source.items.length}` };
  const n = state.source ? state.source.items.length : 0;
  return {
    title: state.source ? state.source.name : "md-wallpaper",
    sub: state.source ? `${n} image${n === 1 ? "" : "s"}` : "",
  };
}

function toggleRecursive(e) {
  state.recursive = e.target.checked;
  if (state.source && state.source.canRecurse) loadSource();
}

function pickRecent(e) {
  const record = state.recents.find((r) => String(r.id) === e.target.value);
  if (record) openRecent(record);
}

function AppTitleBar() {
  const { title, sub } = header();
  const opensHere = state.view === "start" || state.view === "grid";
  const recursable = state.source && state.source.canRecurse && state.view === "grid";
  return html`<${TitleBar} title=${title} titleId="header-title" subtitle=${sub} subtitleId="header-sub">
    <label id="recursive-wrap" class="toggle-chip" title="Include images in subfolders" hidden=${!recursable}>
      <input id="chk-recursive" type="checkbox" checked=${state.recursive} onChange=${toggleRecursive} />
      <span>Subfolders</span>
    </label>
    <span id="recent-wrap" class="control-group" hidden=${state.view !== "grid"}>
      <select id="recent-select" aria-label="Recent folders" title="Recently opened folders" hidden=${state.recents.length === 0} onChange=${pickRecent}>
        ${state.recents.map((r) => html`<option value=${r.id}>${r.name}</option>`)}
      </select>
      <${Button} id="btn-reopen" hidden=${!state.pendingRecent} onClick=${() => openRecent(state.pendingRecent, { ask: true })}>
        ${state.pendingRecent ? `Reopen ${state.pendingRecent.name}` : "Reopen"}
      <//>
    </span>
    <${Button} id="btn-file" hidden=${!opensHere} onClick=${openFilePicker}>Select file…<//>
    <${Button} id="btn-open" variant="primary" hidden=${!opensHere} onClick=${openFolderPicker}>Open folder…<//>
  <//>`;
}

function chooseInputFolder(e) {
  useInputFolder(e.target.files);
  e.target.value = ""; // let the same folder be picked again
}

function StartView() {
  return html`<main id="view-start" class="view start-view" hidden=${state.view !== "start"}>
    <section class="start-card" aria-labelledby="start-title">
      <h1 id="start-title">md-wallpaper</h1>
      <p class="start-lede">View an image and preview how it fits each wallpaper layout.</p>
      <div class="start-actions">
        <${Button} id="start-file" variant="primary" onClick=${openFilePicker}>Select file…<//>
        <${Button} id="start-folder" onClick=${openFolderPicker}>Open folder…<//>
      </div>
      <div class="start-fallback">
        <${Button} id="start-choose" variant="ghost" onClick=${() => $("input-folder").click()}>Choose folder…<//>
        <input id="input-folder" type="file" webkitdirectory hidden aria-label="Folder of images" onChange=${chooseInputFolder} />
        <p class="muted">If Open folder… refuses a folder such as Downloads or your home folder, use this instead. It lists the images read-only and does not remember the folder.</p>
      </div>
      <div id="drop-zone" class="drop-zone">
        <span>Drop an image or a folder here</span>
        <span class="muted">Works from your file manager, on this page or while browsing</span>
      </div>
      <div id="start-recent-wrap" class="start-recent" hidden=${state.recents.length === 0}>
        <h2>Recent folders</h2>
        <ul id="start-recent" class="start-recent-list">
          ${state.recents.map((r) => html`<li key=${r.id}><${Button} class="recent-item" title=${`Open ${r.name}`} onClick=${() => openRecent(r, { ask: true })}>${r.name}<//></li>`)}
        </ul>
      </div>
      <p id="start-status" class="start-status" role="status">${state.startStatus}</p>
    </section>
  </main>`;
}

function ViewerView() {
  const count = state.source ? state.source.items.length : 0;
  return html`<main id="view-viewer" class="view" hidden=${state.view !== "viewer"}>
    <div class="viewer-bar">
      <${Button} id="btn-to-grid" variant="ghost" title="Library (Esc)" onClick=${showGrid}>← Library<//>
      <${Button} id="btn-prev" variant="icon" title="Previous (←)" disabled=${state.index <= 0} onClick=${() => showViewer(state.index - 1)}>‹<//>
      <${Button} id="btn-next" variant="icon" title="Next (→)" disabled=${state.index >= count - 1} onClick=${() => showViewer(state.index + 1)}>›<//>
      <span class="bar-sep"></span>
      <${Button} id="btn-fit" title="Fit to window (f)" onClick=${() => viewer.fit()}>Fit<//>
      <${Button} id="btn-actual" title="100% (1)" onClick=${() => viewer.actual()}>100%<//>
      <${Button} id="btn-zoom-out" variant="icon" title="Zoom out (−)" onClick=${() => viewer.zoomBy(1 / 1.25)}>−<//>
      <${Button} id="btn-zoom-in" variant="icon" title="Zoom in (+)" onClick=${() => viewer.zoomBy(1.25)}>+<//>
      <span class="bar-sep"></span>
      <label class="zoom-field" title="Zoom (%)">
        <input id="zoom-input" type="number" min="2" max="3200" step="10" aria-label="Zoom percent" value=${state.zoomPercent}
          onChange=${(e) => viewer.setPercent(Number(e.target.value))} />%
      </label>
      <${Button} id="btn-fullscreen" title="Full screen (Shift+F)" onClick=${toggleFullscreen}>Full screen<//>
      <span class="bar-sep"></span>
      <${Button} id="btn-crop" title="Frame part of the image for this screen (c)" aria-pressed=${Boolean(state.crop)} onClick=${toggleCrop}>
        ${state.crop ? "Cancel crop" : "Crop to screen"}
      <//>
      <${Button} id="btn-save-crop" variant="primary" hidden=${!state.crop} onClick=${saveCrop}>Use as wallpaper…<//>
      <${Button} id="btn-to-wallpaper" variant="primary" title="Wallpaper layouts (w)" onClick=${showWallpaper}>Wallpaper layouts<//>
      <span id="viewer-info" class="viewer-info">${state.crop ? cropLabel() : state.viewerInfo}</span>
    </div>
    <div id="viewer-stage" class="viewer-stage">
      <img id="viewer-img" alt="" draggable=${false} />
      <div id="viewer-frame" class="crop-frame"></div>
      <div id="viewer-selection" class="zoom-selection"></div>
      <div id="viewer-error" class="status-msg" hidden=${!state.viewerError}>${state.viewerError}</div>
    </div>
  </main>`;
}

function App() {
  return html`
    <${AppTitleBar} />
    <${StartView} />
    <div id="drop-hint" class="drop-hint" hidden=${!state.dropHint}>Drop to open</div>
    <main id="view-grid" class="view" hidden=${state.view !== "grid"}>
      <div id="grid-status" class="status-msg" hidden=${!state.gridStatus}>${state.gridStatus}</div>
      <div id="thumb-grid" class="thumb-grid"></div>
    </main>
    <${ViewerView} />
    <${WallpaperView} active=${state.view === "wallpaper"} onBack=${() => showViewer(state.index)} />`;
}

function renderUI() {
  render(html`<${App} />`, document.body);
}

// --- Wiring ----------------------------------------------------------------------

function bindKeys() {
  window.addEventListener("keydown", (e) => {
    if (e.target && ["INPUT", "SELECT", "TEXTAREA"].includes(e.target.tagName)) return;
    if (e.ctrlKey || e.metaKey || e.altKey) return;
    if (state.view === "wallpaper") {
      if (e.key === "Escape" || e.key === "b") showViewer(state.index);
      else if (e.key === "ArrowLeft") showViewer(state.index - 1);
      else if (e.key === "ArrowRight") showViewer(state.index + 1);
      else wallpaperKey(e.key);
    } else if (state.view === "viewer") {
      if (e.key === "Escape" && state.crop) toggleCrop();
      else if (e.key === "Escape") showGrid();
      else if (e.key === "c") toggleCrop();
      else if (e.key === "F") toggleFullscreen();
      else if (e.key === "ArrowLeft") showViewer(state.index - 1);
      else if (e.key === "ArrowRight") showViewer(state.index + 1);
      else if (e.key === "f") viewer.fit();
      else if (e.key === "1") viewer.actual();
      else if (e.key === "+" || e.key === "=") viewer.zoomBy(1.25);
      else if (e.key === "-") viewer.zoomBy(1 / 1.25);
      else if (e.key === "w") showWallpaper();
    }
  });
  window.addEventListener("resize", () => {
    if (state.view === "wallpaper") renderUI();
  });
}

/** Drag and drop works on every view, so a file can be dropped while one is open. */
function bindDrop() {
  let depth = 0;
  const setHint = (on) => {
    state.dropHint = on;
    renderUI();
  };
  const hasFiles = (e) => Boolean(e.dataTransfer) && Array.from(e.dataTransfer.types || []).includes("Files");
  window.addEventListener("dragenter", (e) => {
    if (!hasFiles(e)) return;
    e.preventDefault();
    depth += 1;
    setHint(true);
  });
  window.addEventListener("dragover", (e) => {
    if (!hasFiles(e)) return;
    e.preventDefault();
    e.dataTransfer.dropEffect = "copy";
  });
  window.addEventListener("dragleave", (e) => {
    if (!hasFiles(e)) return;
    depth = Math.max(0, depth - 1);
    if (depth === 0) setHint(false);
  });
  window.addEventListener("drop", (e) => {
    if (!hasFiles(e)) return;
    e.preventDefault();
    depth = 0;
    setHint(false);
    handleDrop(e.dataTransfer);
  });
}

function init() {
  initWallpaper(renderUI);
  renderUI();
  for (const id of ["viewer-img", "viewer-frame", "viewer-selection"]) $(id).hidden = true;

  viewer = createViewer({
    stage: $("viewer-stage"),
    img: $("viewer-img"),
    frame: $("viewer-frame"),
    selection: $("viewer-selection"),
    onView: ({ percent, crop }) => {
      state.zoomPercent = percent;
      state.crop = crop;
      renderUI();
    },
    onLoaded: (info) => {
      const item = currentItem();
      if (!item) return;
      item.dims = { width: info.width, height: info.height, format: item.format };
      item.size = info.size;
      state.viewerInfo = `${info.width}×${info.height} · ${formatBytes(info.size)}`;
      renderUI();
    },
    onError: (err) => {
      const item = currentItem();
      state.viewerError = `Cannot display ${item ? item.name : "this file"}: ${err.message || err}`;
      renderUI();
    },
  });
  thumbs = createThumbGrid({
    container: $("thumb-grid"),
    scroller: $("view-grid"),
    onOpen: (i) => showViewer(i),
    background: () => getComputedStyle(document.documentElement).getPropertyValue("--thumb-bg").trim() || "#1e1e2e",
  });
  bindKeys();
  bindDrop();

  // The service worker caches every asset at install, so the app runs offline from the cache.
  if ("serviceWorker" in navigator) {
    navigator.serviceWorker.register("/sw.js").catch((err) => console.error("md-wallpaper: service worker failed", err));
  }

  // No files given: the start page, with recent folders one click away.
  refreshRecents();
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
