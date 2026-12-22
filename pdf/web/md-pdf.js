// md-pdf: pdf.js inside an installed web app. No server: files are File System Access handles
// (from the launch queue, the file picker, drag and drop, or the recent list), read with
// File.slice() for range loading and saved in place with createWritable().

import { PDFDataRangeTransport } from "./build/pdf.mjs";

const RANGE_CHUNK_SIZE = 256 * 1024;
const RECENT_LIMIT = 10;
const DB_NAME = "md-pdf";
const KV_STORE = "kv";
const PDF_TYPES = [{ description: "PDF documents", accept: { "application/pdf": [".pdf"] } }];

const state = {
  app: null,
  handle: null, // FileSystemFileHandle; null for a dropped file that gave no handle (Save means Save As)
  name: "",
  baseline: null, // {size, lastModified} of the file as last read or written by us
  dirty: false,
  busy: false,
};

// ---------------------------------------------------------------------------
// Small UI helpers
// ---------------------------------------------------------------------------

let toastTimer = null;
function showToast(msg, kind = "ok", durationMs = 2400) {
  let el = document.getElementById("mdpdf-toast");
  if (!el) {
    el = document.createElement("div");
    el.id = "mdpdf-toast";
    document.body.appendChild(el);
  }
  el.textContent = msg;
  el.className = `show ${kind}`;
  if (toastTimer) clearTimeout(toastTimer);
  toastTimer = setTimeout(() => {
    el.className = kind;
  }, durationMs);
}

function errorText(err) {
  return err?.message || String(err);
}

function updateTitle() {
  document.title = state.name ? `${state.dirty ? "• " : ""}${state.name}` : "md-pdf";
}

function enableSaveButtons() {
  for (const id of ["downloadButton", "secondaryDownload"]) {
    const el = document.getElementById(id);
    if (el) {
      el.disabled = false;
      el.hidden = false;
    }
  }
}

function showModal({ title, message, buttons }) {
  return new Promise((resolve) => {
    const backdrop = document.createElement("div");
    backdrop.className = "mdpdf-modal-backdrop";
    const modal = document.createElement("div");
    modal.className = "mdpdf-modal";
    const h3 = document.createElement("h3");
    h3.textContent = title;
    const p = document.createElement("p");
    p.textContent = message;
    const row = document.createElement("div");
    row.className = "mdpdf-modal-buttons";
    modal.append(h3, p, row);

    const close = (id) => {
      window.removeEventListener("keydown", onKey, true);
      backdrop.remove();
      resolve(id);
    };
    const onKey = (e) => {
      if (e.key === "Escape") {
        e.preventDefault();
        e.stopPropagation();
        close("cancel");
      }
    };
    window.addEventListener("keydown", onKey, true);
    for (const b of buttons) {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = `mdpdf-btn${b.primary ? " mdpdf-btn-primary" : ""}`;
      btn.textContent = b.label;
      btn.addEventListener("click", () => close(b.id));
      row.appendChild(btn);
    }
    backdrop.appendChild(modal);
    document.body.appendChild(backdrop);
  });
}

async function confirmDiscard() {
  const choice = await showModal({
    title: "Discard unsaved changes?",
    message: `${state.name} has annotations that were not saved.`,
    buttons: [
      { id: "cancel", label: "Cancel" },
      { id: "discard", label: "Discard changes", primary: true },
    ],
  });
  return choice === "discard";
}

// ---------------------------------------------------------------------------
// IndexedDB: recent files (FileSystemFileHandles are structured-cloneable)
// ---------------------------------------------------------------------------

function openDb() {
  return new Promise((resolve, reject) => {
    const req = indexedDB.open(DB_NAME, 1);
    req.onupgradeneeded = () => req.result.createObjectStore(KV_STORE);
    req.onsuccess = () => resolve(req.result);
    req.onerror = () => reject(req.error);
  });
}

async function kvGet(key) {
  const db = await openDb();
  return new Promise((resolve, reject) => {
    const req = db.transaction(KV_STORE).objectStore(KV_STORE).get(key);
    req.onsuccess = () => resolve(req.result);
    req.onerror = () => reject(req.error);
  });
}

async function kvSet(key, value) {
  const db = await openDb();
  return new Promise((resolve, reject) => {
    const tx = db.transaction(KV_STORE, "readwrite");
    tx.objectStore(KV_STORE).put(value, key);
    tx.oncomplete = () => resolve();
    tx.onerror = () => reject(tx.error);
  });
}

async function getRecent() {
  try {
    const list = await kvGet("recent");
    return Array.isArray(list) ? list : [];
  } catch {
    return [];
  }
}

async function addRecent(handle) {
  const kept = [];
  for (const entry of await getRecent()) {
    try {
      if (!(await entry.handle.isSameEntry(handle))) kept.push(entry);
    } catch {}
  }
  kept.unshift({ handle, name: handle.name, opened: Date.now() });
  await kvSet("recent", kept.slice(0, RECENT_LIMIT));
}

// ---------------------------------------------------------------------------
// Open screen (shown when the app starts without a file)
// ---------------------------------------------------------------------------

let openScreenEl = null;

function ensureOpenScreen() {
  if (openScreenEl) return openScreenEl;
  const el = document.createElement("div");
  el.id = "mdpdf-open-screen";
  el.className = "hidden";
  el.innerHTML = `
    <div class="mdpdf-card">
      <div class="mdpdf-header">
        <img src="/icon.svg" alt="" />
        <div>
          <h1>md-pdf</h1>
          <p>PDF viewer &amp; annotator. Saves straight back to the file.</p>
        </div>
      </div>
      <div class="mdpdf-actions">
        <button id="mdpdf-choose-btn" class="mdpdf-btn mdpdf-btn-primary" type="button">Open PDF…</button>
        <span class="mdpdf-hint">or drop a PDF anywhere in this window</span>
      </div>
      <div id="mdpdf-open-error" class="mdpdf-error hidden"></div>
      <div class="mdpdf-recent" id="mdpdf-recent-section">
        <h2>Recent</h2>
        <ul id="mdpdf-recent-list" class="mdpdf-recent-list"></ul>
      </div>
    </div>`;
  document.body.appendChild(el);
  openScreenEl = el;
  el.querySelector("#mdpdf-choose-btn").addEventListener("click", () => pickAndOpen());
  return el;
}

async function showOpenScreen(errorMsg = "") {
  const el = ensureOpenScreen();
  const list = el.querySelector("#mdpdf-recent-list");
  const section = el.querySelector("#mdpdf-recent-section");
  const errorEl = el.querySelector("#mdpdf-open-error");
  const recent = await getRecent();
  list.innerHTML = "";
  section.style.display = recent.length ? "" : "none";
  for (const entry of recent) {
    const li = document.createElement("li");
    const btn = document.createElement("button");
    btn.type = "button";
    btn.textContent = entry.name;
    btn.title = entry.name;
    btn.addEventListener("click", () => openFromHandle(entry.handle));
    li.appendChild(btn);
    list.appendChild(li);
  }
  errorEl.textContent = errorMsg;
  errorEl.classList.toggle("hidden", !errorMsg);
  el.classList.remove("hidden");
}

function hideOpenScreen() {
  openScreenEl?.classList.add("hidden");
}

// ---------------------------------------------------------------------------
// Opening
// ---------------------------------------------------------------------------

// pdf.js range transport backed by File.slice(): only the bytes pdf.js asks for are read.
class FileSliceRangeTransport extends PDFDataRangeTransport {
  constructor(file) {
    super(file.size, null, false, file.name);
    this._file = file;
    this._aborted = false;
  }

  requestDataRange(begin, end) {
    if (this._aborted) return;
    this._file
      .slice(begin, end)
      .arrayBuffer()
      .then((ab) => {
        if (!this._aborted) this.onDataRange(begin, new Uint8Array(ab));
      })
      .catch((err) => {
        console.error("md-pdf: read failed (the file may have changed on disk):", err);
      });
  }

  abort() {
    this._aborted = true;
  }
}

async function appReady() {
  while (!state.app) await new Promise((r) => setTimeout(r, 10));
  await state.app.initializedPromise;
}

async function fileFromHandle(handle) {
  let perm = await handle.queryPermission({ mode: "read" });
  if (perm !== "granted") perm = await handle.requestPermission({ mode: "read" });
  if (perm !== "granted") throw new Error(`Permission to read ${handle.name} was not granted`);
  return handle.getFile();
}

// Opens a file in this window. `handle` is null for a dropped file that gave no handle.
async function openDocument(handle, file, { discard = false } = {}) {
  if (state.dirty && !discard && !(await confirmDiscard())) return false;
  await appReady();
  state.handle = handle;
  state.name = file.name;
  state.baseline = { size: file.size, lastModified: file.lastModified };
  state.dirty = false;
  try {
    await state.app.open({
      range: new FileSliceRangeTransport(file),
      length: file.size,
      rangeChunkSize: RANGE_CHUNK_SIZE,
      disableAutoFetch: true,
      disableStream: true,
      originalUrl: "md-pdf://" + encodeURIComponent(file.name),
    });
  } catch (err) {
    await showOpenScreen(`Could not open ${file.name}: ${errorText(err)}`);
    return false;
  }
  hideOpenScreen();
  if (handle) addRecent(handle).catch(() => {});
  enableSaveButtons();
  updateTitle();
  return true;
}

async function openFromHandle(handle, options) {
  try {
    return await openDocument(handle, await fileFromHandle(handle), options);
  } catch (err) {
    await showOpenScreen(errorText(err));
    return false;
  }
}

async function pickAndOpen() {
  let handle;
  try {
    [handle] = await window.showOpenFilePicker({ types: PDF_TYPES, multiple: false });
  } catch (err) {
    if (err.name !== "AbortError") await showOpenScreen(errorText(err));
    return;
  }
  await openFromHandle(handle);
}

// ---------------------------------------------------------------------------
// Saving
// ---------------------------------------------------------------------------

async function collectSavedPdfBytes() {
  const app = state.app;
  if (!app?.pdfDocument) throw new Error("No PDF document is open");
  app.pdfViewer?._layerProperties?.annotationEditorUIManager?.endCurrentEditing();
  await app.pdfScriptingManager?.dispatchWillSave?.();
  const data = await app.pdfDocument.saveDocument(app.externalServices?.printToPDF);
  return data instanceof Uint8Array ? data : new Uint8Array(data);
}

async function diskVersion(handle) {
  const file = await handle.getFile();
  return { size: file.size, lastModified: file.lastModified };
}

function sameVersion(a, b) {
  return a.size === b.size && a.lastModified === b.lastModified;
}

async function grantWrite(handle) {
  if ((await handle.queryPermission({ mode: "readwrite" })) === "granted") return true;
  return (await handle.requestPermission({ mode: "readwrite" })) === "granted";
}

// createWritable() writes a swap file and renames it over the original on close, so a failed
// write leaves the old file in place. Permissions are kept by the browser.
async function writeHandle(handle, bytes) {
  const writable = await handle.createWritable();
  try {
    await writable.write(bytes);
    await writable.close();
  } catch (err) {
    await writable.abort().catch(() => {});
    throw err;
  }
}

function markClean() {
  state.dirty = false;
  state.app?.pdfDocument?.annotationStorage?.resetModified?.();
  updateTitle();
}

// Writes the current document to the file it was opened from.
async function commit(handle) {
  const bytes = await collectSavedPdfBytes();
  await writeHandle(handle, bytes);
  state.baseline = await diskVersion(handle);
  markClean();
  showToast(`Saved ${state.name}`, "ok", 1800);
  return true;
}

async function save() {
  if (!state.app?.pdfDocument || state.busy) return false;
  if (!state.handle) return saveAs();
  state.busy = true;
  let conflict = false;
  try {
    if (!(await grantWrite(state.handle))) {
      showToast("Write permission was not granted; nothing was saved", "err", 4500);
      return false;
    }
    // Refuse to overwrite a file another program or window changed since we read it.
    if (!sameVersion(await diskVersion(state.handle), state.baseline)) {
      conflict = true;
    } else {
      return await commit(state.handle);
    }
  } catch (err) {
    showToast(`Save failed: ${errorText(err)}`, "err", 4500);
    return false;
  } finally {
    state.busy = false;
  }
  return conflict ? resolveConflict() : false;
}

async function resolveConflict() {
  const choice = await showModal({
    title: "File changed on disk",
    message:
      `${state.name} was modified by another program or window after you opened it. ` +
      "Choose what happens to your unsaved annotations.",
    buttons: [
      { id: "cancel", label: "Cancel" },
      { id: "saveas", label: "Save As copy…" },
      { id: "reload", label: "Reload from disk (discard mine)" },
      { id: "overwrite", label: "Overwrite anyway", primary: true },
    ],
  });
  if (choice === "overwrite") {
    state.busy = true;
    try {
      return await commit(state.handle);
    } catch (err) {
      showToast(`Save failed: ${errorText(err)}`, "err", 4500);
      return false;
    } finally {
      state.busy = false;
    }
  }
  if (choice === "reload") {
    return openFromHandle(state.handle, { discard: true });
  }
  if (choice === "saveas") return saveAs();
  return false;
}

async function saveAs() {
  if (!state.app?.pdfDocument || state.busy) return false;
  state.busy = true;
  try {
    const suggestedName = state.name.replace(/\.pdf$/i, "") + "-annotated.pdf";
    let handle;
    try {
      handle = await window.showSaveFilePicker({ suggestedName, types: PDF_TYPES });
    } catch (err) {
      if (err.name === "AbortError") return false;
      throw err;
    }
    await writeHandle(handle, await collectSavedPdfBytes());
    state.handle = handle;
    state.name = handle.name;
    state.baseline = await diskVersion(handle);
    markClean();
    addRecent(handle).catch(() => {});
    showToast(`Saved copy: ${handle.name}`, "ok", 2200);
    return true;
  } catch (err) {
    showToast(`Save As failed: ${errorText(err)}`, "err", 4500);
    return false;
  } finally {
    state.busy = false;
  }
}

// ---------------------------------------------------------------------------
// Wiring
// ---------------------------------------------------------------------------

document.addEventListener("webviewerloaded", () => {
  const opts = window.PDFViewerApplicationOptions;
  if (!opts) return;
  opts.set("defaultUrl", "");
  opts.set("workerSrc", "./build/pdf.worker.mjs");
  opts.set("sandboxBundleSrc", "./build/pdf.sandbox.mjs");
  opts.set("rendererSrc", "./build/pdf.renderer.mjs");
  opts.set("disableAutoFetch", true);
  opts.set("disableStream", true);
  opts.set("enableSignatureEditor", true);
  opts.set("enableHighlightFloatingButton", true);
  opts.set("enableComment", true);
  opts.set("enableAltTextModelDownload", false);
  opts.set("enableGuessAltText", false);
});

// The service worker caches every asset at install, so the app runs offline from the cache.
if ("serviceWorker" in navigator) {
  navigator.serviceWorker.register("/sw.js").catch((err) => console.error("md-pdf: service worker failed", err));
}

// Files handed over by the OS (double-click, `md-pdf file.pdf`, "Open with"). Each launch
// gets its own window (launch_handler navigate-new). A launch without files shows the open screen.
if ("launchQueue" in window) {
  window.launchQueue.setConsumer(async (params) => {
    const handle = params.files?.[0];
    if (!handle) {
      await showOpenScreen("");
      return;
    }
    await openFromHandle(handle);
  });
}

function attachAnnotationListeners(pdfDocument) {
  const storage = pdfDocument?.annotationStorage;
  if (!storage) return;
  storage.onSetModified = () => {
    state.dirty = true;
    enableSaveButtons();
    updateTitle();
  };
  storage.onResetModified = () => {
    state.dirty = false;
    updateTitle();
  };
}

async function bootstrap() {
  while (!window.PDFViewerApplication) {
    await new Promise((r) => setTimeout(r, 10));
  }
  const app = window.PDFViewerApplication;
  state.app = app;
  await app.initializedPromise;

  app.setTitle = () => updateTitle();
  app._hasChanges = () => state.dirty;
  // pdf.js installs its own change hooks per document; ours must win.
  app._initializeAnnotationStorageCallbacks = (pdfDocument) => {
    if (pdfDocument === app.pdfDocument) attachAnnotationListeners(pdfDocument);
  };

  app.downloadOrSave = save;
  app.save = save;
  app.download = save;
  if (app.downloadManager) app.downloadManager.download = save;

  app.eventBus.on("documentloaded", ({ source }) => {
    attachAnnotationListeners(source?.pdfDocument || app.pdfDocument);
    enableSaveButtons();
    updateTitle();
  });
  app.eventBus.on("annotationeditorstateschanged", () => updateTitle());

  window.addEventListener(
    "keydown",
    (e) => {
      if (!(e.ctrlKey || e.metaKey)) return;
      const key = e.key.toLowerCase();
      if (key === "s") {
        e.preventDefault();
        e.stopPropagation();
        if (e.shiftKey) saveAs();
        else save();
      } else if (key === "o" && !e.shiftKey) {
        e.preventDefault();
        e.stopPropagation();
        pickAndOpen();
      }
    },
    true
  );

  window.addEventListener("beforeunload", (e) => {
    if (state.dirty) {
      e.preventDefault();
      e.returnValue = "";
    }
  });

  window.addEventListener("dragover", (e) => {
    e.preventDefault();
    document.body.classList.add("mdpdf-dragover");
  });
  window.addEventListener("dragleave", (e) => {
    if (e.relatedTarget === null) document.body.classList.remove("mdpdf-dragover");
  });
  window.addEventListener("drop", async (e) => {
    e.preventDefault();
    document.body.classList.remove("mdpdf-dragover");
    const item = [...(e.dataTransfer?.items ?? [])].find((i) => i.kind === "file");
    if (!item) return;
    let handle = null;
    if (item.getAsFileSystemHandle) {
      try {
        handle = await item.getAsFileSystemHandle();
      } catch {}
    }
    if (handle?.kind === "file") {
      await openFromHandle(handle);
      return;
    }
    const file = e.dataTransfer.files[0];
    if (!file || !/\.pdf$/i.test(file.name)) {
      await showOpenScreen(`${file?.name ?? "That item"} is not a PDF`);
      return;
    }
    await openDocument(null, file);
  });

  if (navigator.windowControlsOverlay) {
    const syncWco = () =>
      document.documentElement.classList.toggle("mdpdf-wco", Boolean(navigator.windowControlsOverlay.visible));
    navigator.windowControlsOverlay.addEventListener("geometrychange", syncWco);
    syncWco();
  }

  window.__mdPdf = { state, app, openDocument, openFromHandle, save, saveAs, fileFromHandle };

  // Without a launch (for example the app was started from its window menu), offer the picker.
  setTimeout(() => {
    if (!state.app.pdfDocument && !state.name) showOpenScreen("");
  }, 1500);
}

bootstrap();
