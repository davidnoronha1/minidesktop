// md-pdf integration layer for vendored Mozilla pdf.js viewer.
// Uses aerogel's file capability (`/_aerogel/file/<token>`) for byte-range
// loading, atomic streaming PUT saves, and incremental append-style saves.

import { PDFDataRangeTransport } from "./build/pdf.mjs";

const RECENT_KEY = "md-pdf.recentFiles.v1";
const RANGE_CHUNK_SIZE = 256 * 1024;

const state = {
  path: null,
  filename: "md-pdf",
  token: null,
  etag: null,
  size: 0,
  mtimeMs: 0,
  mode: 0,
  dirty: false,
  isNative: false,
  saving: false,
  renderedReported: false,
  lastSaveMode: null,
  lastSaveBytes: 0,
  app: null,
};

function basename(p) {
  if (!p) return "md-pdf";
  const i = Math.max(p.lastIndexOf("/"), p.lastIndexOf("\\"));
  return i >= 0 ? p.slice(i + 1) : p;
}

function getRecentFiles() {
  try {
    const raw = localStorage.getItem(RECENT_KEY);
    const list = raw ? JSON.parse(raw) : [];
    return Array.isArray(list) ? list : [];
  } catch {
    return [];
  }
}

function addRecentFile(path) {
  if (!path) return;
  const list = getRecentFiles().filter((p) => p !== path);
  list.unshift(path);
  try {
    localStorage.setItem(RECENT_KEY, JSON.stringify(list.slice(0, 10)));
  } catch {}
}

function updateTitle() {
  if (!state.path) {
    document.title = "md-pdf";
    return;
  }
  document.title = `${state.dirty ? "• " : ""}${state.filename}`;
}

function toSameOriginUrl(absOrRel) {
  return new URL(absOrRel, window.location.origin).pathname;
}

async function sha256Hex(uint8Slice) {
  const buf = await crypto.subtle.digest("SHA-256", uint8Slice);
  const view = new Uint8Array(buf);
  let out = "";
  for (let i = 0; i < view.length; i++) {
    out += view[i].toString(16).padStart(2, "0");
  }
  return out;
}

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

// ---------------------------------------------------------------------------
// PDFDataRangeTransport backed by File.slice() for picker / drag-and-drop
// ---------------------------------------------------------------------------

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
        if (!this._aborted) {
          this.onDataRange(begin, new Uint8Array(ab));
        }
      })
      .catch((err) => {
        console.error("FileSliceRangeTransport read error:", err);
      });
  }

  abort() {
    this._aborted = true;
  }
}

// ---------------------------------------------------------------------------
// Open-file screen & modal UI
// ---------------------------------------------------------------------------

let openScreenEl = null;
let openErrorEl = null;
let openPathInput = null;
let recentListEl = null;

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
          <p>Fast PDF viewer &amp; annotator with range loading and in-place save</p>
        </div>
      </div>
      <form id="mdpdf-open-form" class="mdpdf-row">
        <input id="mdpdf-open-path" class="mdpdf-input" type="text"
               placeholder="/path/to/document.pdf" autocomplete="off" spellcheck="false" />
        <button class="mdpdf-btn mdpdf-btn-primary" type="submit">Open</button>
      </form>
      <div class="mdpdf-actions">
        <button id="mdpdf-choose-btn" class="mdpdf-btn" type="button">Choose file…</button>
        <span class="mdpdf-hint">or drag &amp; drop a PDF onto this window</span>
        <input id="mdpdf-file-picker" type="file" accept="application/pdf,.pdf" hidden />
      </div>
      <div id="mdpdf-open-error" class="mdpdf-error hidden"></div>
      <div class="mdpdf-recent" id="mdpdf-recent-section">
        <h2>Recent</h2>
        <ul id="mdpdf-recent-list" class="mdpdf-recent-list"></ul>
      </div>
    </div>
  `;
  document.body.appendChild(el);
  openScreenEl = el;
  openErrorEl = el.querySelector("#mdpdf-open-error");
  openPathInput = el.querySelector("#mdpdf-open-path");
  recentListEl = el.querySelector("#mdpdf-recent-list");

  el.querySelector("#mdpdf-open-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    const p = openPathInput.value.trim();
    if (!p) return;
    await openNativeFile(p);
  });

  const picker = el.querySelector("#mdpdf-file-picker");
  el.querySelector("#mdpdf-choose-btn").addEventListener("click", () => picker.click());
  picker.addEventListener("change", async () => {
    const file = picker.files?.[0];
    picker.value = "";
    if (!file) return;
    await openBrowserFile(file);
  });

  return el;
}

function showOpenScreen(errorMsg = "") {
  const el = ensureOpenScreen();
  const recent = getRecentFiles();
  recentListEl.innerHTML = "";
  const section = el.querySelector("#mdpdf-recent-section");
  if (recent.length === 0) {
    section.style.display = "none";
  } else {
    section.style.display = "";
    for (const p of recent) {
      const li = document.createElement("li");
      const btn = document.createElement("button");
      btn.type = "button";
      btn.textContent = p;
      btn.title = p;
      btn.addEventListener("click", () => openNativeFile(p));
      li.appendChild(btn);
      recentListEl.appendChild(li);
    }
  }
  if (errorMsg) {
    openErrorEl.textContent = errorMsg;
    openErrorEl.classList.remove("hidden");
  } else {
    openErrorEl.classList.add("hidden");
  }
  el.classList.remove("hidden");
  setTimeout(() => openPathInput?.focus(), 20);
}

function hideOpenScreen() {
  openScreenEl?.classList.add("hidden");
}

function showModal({ title, message, inputValue = null, inputPlaceholder = "", buttons = [] }) {
  return new Promise((resolve) => {
    const backdrop = document.createElement("div");
    backdrop.className = "mdpdf-modal-backdrop";
    const modal = document.createElement("div");
    modal.className = "mdpdf-modal";

    const h3 = document.createElement("h3");
    h3.textContent = title;
    modal.appendChild(h3);

    if (message) {
      const p = document.createElement("p");
      p.textContent = message;
      modal.appendChild(p);
    }

    let inputEl = null;
    if (inputValue !== null) {
      inputEl = document.createElement("input");
      inputEl.type = "text";
      inputEl.className = "mdpdf-input";
      inputEl.style.width = "100%";
      inputEl.style.boxSizing = "border-box";
      inputEl.value = inputValue;
      inputEl.placeholder = inputPlaceholder;
      modal.appendChild(inputEl);
    }

    const btnRow = document.createElement("div");
    btnRow.className = "mdpdf-modal-buttons";

    const close = (result) => {
      backdrop.remove();
      window.removeEventListener("keydown", onKey, true);
      resolve({ action: result, value: inputEl ? inputEl.value.trim() : null });
    };

    const onKey = (e) => {
      if (e.key === "Escape") {
        e.preventDefault();
        e.stopPropagation();
        close("cancel");
      } else if (e.key === "Enter" && inputEl) {
        e.preventDefault();
        e.stopPropagation();
        close("ok");
      }
    };
    window.addEventListener("keydown", onKey, true);

    for (const b of buttons) {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = `mdpdf-btn${b.primary ? " mdpdf-btn-primary" : ""}`;
      btn.textContent = b.label;
      btn.addEventListener("click", () => close(b.action));
      btnRow.appendChild(btn);
    }
    modal.appendChild(btnRow);
    backdrop.appendChild(modal);
    document.body.appendChild(backdrop);

    if (inputEl) {
      inputEl.focus();
      inputEl.select();
    }
  });
}

// ---------------------------------------------------------------------------
// Native bridge & file capability helpers
// ---------------------------------------------------------------------------

async function getBridge() {
  if (!window.aerogel) {
    throw new Error("Aerogel bridge is unavailable");
  }
  await window.aerogel.ready;
  return window.aerogel;
}

function attachAnnotationListeners(pdfDocument) {
  if (!pdfDocument?.annotationStorage) return;
  const storage = pdfDocument.annotationStorage;
  storage.onSetModified = () => {
    state.dirty = true;
    if (state.app) state.app._annotationStorageModified = true;
    updateTitle();
  };
  storage.onResetModified = () => {
    state.dirty = false;
    if (state.app) delete state.app._annotationStorageModified;
    updateTitle();
  };
}

function fileEndpointPath(token) {
  const bridge = window.aerogel;
  if (bridge && typeof bridge.fileUrl === "function") {
    return toSameOriginUrl(bridge.fileUrl(token));
  }
  return `/_aerogel/file/${encodeURIComponent(token)}`;
}

async function openGrantedFile({ path, token, etag, size, mtimeMs, mode }) {
  const app = state.app;
  state.dirty = false;
  if (app) delete app._annotationStorageModified;

  state.path = path;
  state.filename = basename(path);
  state.token = token;
  state.etag = etag;
  state.size = size;
  state.mtimeMs = mtimeMs;
  state.mode = mode;
  state.isNative = true;
  state.dirty = false;
  state.renderedReported = false;
  addRecentFile(path);

  const url = fileEndpointPath(token);
  await app.open({
    url,
    length: size,
    rangeChunkSize: RANGE_CHUNK_SIZE,
    disableAutoFetch: true,
    disableStream: true,
    originalUrl: "md-pdf://" + encodeURIComponent(path),
  });
  hideOpenScreen();
  updateTitle();
  return true;
}

async function openNativeFile(filePath) {
  try {
    const bridge = await getBridge();
    const res = await bridge.call("open_file", {
      path: filePath,
      prevToken: state.token || "",
    });
    if (!res.ok) {
      const msg = res.errorMsg || `Could not open ${filePath}`;
      showOpenScreen(msg);
      showToast(msg, "err", 4000);
      return false;
    }
    return await openGrantedFile({
      path: res.path,
      token: res.token,
      etag: res.etag,
      size: res.size,
      mtimeMs: res.mtimeMs,
      mode: res.mode,
    });
  } catch (err) {
    const msg = err?.message || String(err);
    showOpenScreen(msg);
    showToast(`Open failed: ${msg}`, "err", 4000);
    return false;
  }
}

async function openBrowserFile(file) {
  try {
    // Revoke any previous native grant since this file is loaded locally via File.slice().
    if (state.token && window.aerogel) {
      const prev = state.token;
      getBridge()
        .then((b) => b.call("revoke_file", { token: prev }))
        .catch(() => {});
    }

    const app = state.app;
    state.dirty = false;
    if (app) delete app._annotationStorageModified;

    state.path = file.name;
    state.filename = file.name;
    state.token = null;
    state.etag = null;
    state.size = file.size;
    state.mtimeMs = 0;
    state.mode = 0;
    state.isNative = false;
    state.dirty = false;
    state.renderedReported = false;

    const range = new FileSliceRangeTransport(file);
    await app.open({
      range,
      length: file.size,
      rangeChunkSize: RANGE_CHUNK_SIZE,
      disableAutoFetch: true,
      disableStream: true,
      originalUrl: "md-pdf://" + encodeURIComponent(file.name),
    });
    hideOpenScreen();
    updateTitle();
    showToast("Opened via range transport — use Ctrl+Shift+S to save as a copy", "warn", 3500);
    return true;
  } catch (err) {
    const msg = err?.message || String(err);
    showOpenScreen(msg);
    return false;
  }
}

async function collectSavedPdfBytes() {
  const app = state.app;
  if (!app?.pdfDocument) {
    throw new Error("No PDF document is open");
  }
  app.pdfViewer?._layerProperties?.annotationEditorUIManager?.endCurrentEditing();
  await app.pdfScriptingManager?.dispatchWillSave?.();
  const data = await app.pdfDocument.saveDocument(app.externalServices?.printToPDF);
  return data instanceof Uint8Array ? data : new Uint8Array(data);
}

async function handleConflict(currentPath, reason) {
  const choice = await showModal({
    title: "File changed on disk",
    message: `${reason}\n\n${currentPath}`,
    buttons: [
      { label: "Cancel", action: "cancel" },
      { label: "Save As Copy…", action: "saveas" },
      { label: "Reload from Disk", action: "reload" },
      { label: "Overwrite Anyway", action: "overwrite", primary: true },
    ],
  });
  if (choice.action === "overwrite") {
    return saveInPlace(true);
  }
  if (choice.action === "reload") {
    return openNativeFile(currentPath);
  }
  if (choice.action === "saveas") {
    return promptSaveAs();
  }
  return false;
}

async function putFile(token, body, headers) {
  const url = fileEndpointPath(token);
  return fetch(url, {
    method: "PUT",
    headers,
    body,
  });
}

async function saveInPlace(force = false) {
  if (!state.app?.pdfDocument) return false;
  if (!state.isNative || !state.token) {
    return promptSaveAs();
  }
  if (state.saving) return false;
  state.saving = true;
  const wasDirty = state.dirty;

  try {
    const bytes = await collectSavedPdfBytes();
    const baseLen = state.size;
    let resp = null;
    let saveMode = "full";
    let sentLen = bytes.byteLength;

    const baseHeaders = force
      ? { "X-Aerogel-Force": "1" }
      : { "If-Match": `"${state.etag}"` };

    // Try incremental append-style PUT first when the output grows from the original size.
    if (!force && baseLen > 0 && bytes.byteLength >= baseLen && window.crypto?.subtle) {
      const prefixSha = await sha256Hex(bytes.subarray(0, baseLen));
      const tail = bytes.subarray(baseLen);
      saveMode = "append";
      sentLen = tail.byteLength;
      resp = await putFile(state.token, tail, {
        ...baseHeaders,
        "Content-Type": "application/octet-stream",
        "X-Aerogel-Base-Length": String(baseLen),
        "X-Aerogel-Base-Sha256": prefixSha,
      });

      // Base hash mismatch (non-incremental PDF rewrite) -> fall back to full PUT.
      if (resp.status === 409) {
        saveMode = "full";
        sentLen = bytes.byteLength;
        resp = await putFile(state.token, bytes, {
          ...baseHeaders,
          "Content-Type": "application/pdf",
        });
      }
    } else {
      resp = await putFile(state.token, bytes, {
        ...baseHeaders,
        "Content-Type": "application/pdf",
      });
    }

    if (resp.status === 412) {
      state.saving = false;
      state.dirty = wasDirty;
      updateTitle();
      let detail = "Another program modified this file after you opened it.";
      try {
        const j = await resp.json();
        if (j?.error) detail = `${detail} (${j.error})`;
      } catch {}
      return handleConflict(state.path, detail);
    }

    if (!resp.ok) {
      state.dirty = wasDirty;
      updateTitle();
      const txt = await resp.text().catch(() => "");
      showToast(`Save failed (${resp.status}): ${txt || resp.statusText}`, "err", 4500);
      return false;
    }

    const result = await resp.json();
    state.etag = result.etag;
    state.size = result.size;
    state.mtimeMs = result.mtimeMs;
    state.mode = result.mode;
    state.lastSaveMode = saveMode;
    state.lastSaveBytes = sentLen;
    state.dirty = false;
    delete state.app._annotationStorageModified;
    state.app.pdfDocument.annotationStorage?.resetModified?.();
    await state.app.pdfScriptingManager?.dispatchDidSave?.();
    updateTitle();
    const label = saveMode === "append" ? `incremental, ${sentLen} B` : `${sentLen} B`;
    showToast(`Saved ${state.filename} (${label})`, "ok", 1800);
    return true;
  } catch (err) {
    state.dirty = wasDirty;
    updateTitle();
    showToast(`Save failed: ${err?.message || err}`, "err", 4500);
    return false;
  } finally {
    state.saving = false;
  }
}

async function saveAs(destPath, force = false) {
  if (!state.app?.pdfDocument || !destPath) return false;
  if (state.saving) return false;
  state.saving = true;
  const wasDirty = state.dirty;

  try {
    const bridge = await getBridge();
    const bytes = await collectSavedPdfBytes();
    const prevToken = state.token;
    const res = await bridge.call("save_file", {
      path: destPath,
      data: bytes,
      expectedMtimeMs: 0,
      expectedSize: 0,
      force,
      createNew: true,
    });

    if (res.conflict) {
      state.saving = false;
      const choice = await showModal({
        title: "File already exists",
        message: `Overwrite existing file?\n\n${destPath}`,
        buttons: [
          { label: "Cancel", action: "cancel" },
          { label: "Overwrite", action: "overwrite", primary: true },
        ],
      });
      if (choice.action === "overwrite") {
        return saveAs(destPath, true);
      }
      return false;
    }

    if (!res.ok) {
      state.dirty = wasDirty;
      updateTitle();
      showToast(`Save As failed: ${res.errorMsg || "unknown error"}`, "err", 4500);
      return false;
    }

    if (prevToken && res.token && prevToken !== res.token) {
      bridge.call("revoke_file", { token: prevToken }).catch(() => {});
    }

    state.path = res.path;
    state.filename = basename(res.path);
    state.token = res.token || null;
    state.etag = res.etag || null;
    state.size = res.size;
    state.mtimeMs = res.mtimeMs;
    state.mode = res.mode;
    state.isNative = Boolean(res.token);
    state.lastSaveMode = "save_as";
    state.lastSaveBytes = bytes.byteLength;
    state.dirty = false;
    delete state.app._annotationStorageModified;
    state.app.pdfDocument.annotationStorage?.resetModified?.();
    addRecentFile(res.path);
    await state.app.pdfScriptingManager?.dispatchDidSave?.();
    updateTitle();
    showToast(`Saved copy: ${state.filename}`, "ok", 2200);
    return true;
  } catch (err) {
    state.dirty = wasDirty;
    updateTitle();
    showToast(`Save As failed: ${err?.message || err}`, "err", 4500);
    return false;
  } finally {
    state.saving = false;
  }
}

function defaultSaveAsPath() {
  if (!state.path) return "";
  if (state.path.endsWith(".pdf")) {
    return `${state.path.slice(0, -4)}-annotated.pdf`;
  }
  return `${state.path}-annotated.pdf`;
}

async function promptSaveAs() {
  if (!state.app?.pdfDocument) return false;
  const result = await showModal({
    title: "Save As Copy",
    message: "Enter the destination path for the annotated PDF:",
    inputValue: defaultSaveAsPath(),
    inputPlaceholder: "/path/to/copy.pdf",
    buttons: [
      { label: "Cancel", action: "cancel" },
      { label: "Save", action: "ok", primary: true },
    ],
  });
  if (result.action === "ok" && result.value) {
    return saveAs(result.value, false);
  }
  return false;
}

// ---------------------------------------------------------------------------
// Wire up pdf.js lifecycle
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

async function bootstrap() {
  while (!window.PDFViewerApplication) {
    await new Promise((r) => setTimeout(r, 10));
  }
  const app = window.PDFViewerApplication;
  state.app = app;
  await app.initializedPromise;

  app.setTitle = () => updateTitle();
  app._hasChanges = () => state.dirty;
  // Override pdf.js's callback installer so it never overwrites our dirty-state hooks.
  app._initializeAnnotationStorageCallbacks = (pdfDocument) => {
    if (pdfDocument !== app.pdfDocument) return;
    attachAnnotationListeners(pdfDocument);
  };

  app.downloadOrSave = () => saveInPlace(false);
  app.save = () => saveInPlace(false);
  app.download = () => saveInPlace(false);
  if (app.downloadManager) {
    app.downloadManager.download = () => {
      saveInPlace(false);
    };
  }

  app.eventBus.on("documentloaded", ({ source }) => {
    attachAnnotationListeners(source?.pdfDocument || app.pdfDocument);
    updateTitle();
  });

  app.eventBus.on("annotationeditorstateschanged", () => {
    updateTitle();
  });

  app.eventBus.on("pagerendered", () => {
    if (!state.renderedReported) {
      state.renderedReported = true;
      fetch("/_mdpdf/rendered").catch(() => {});
    }
  });

  window.addEventListener(
    "keydown",
    (e) => {
      const mod = e.ctrlKey || e.metaKey;
      if (!mod) return;
      const key = e.key.toLowerCase();
      if (key === "s" && e.shiftKey) {
        e.preventDefault();
        e.stopPropagation();
        promptSaveAs();
      } else if (key === "s" && !e.shiftKey) {
        e.preventDefault();
        e.stopPropagation();
        saveInPlace(false);
      } else if (key === "o" && !e.shiftKey) {
        e.preventDefault();
        e.stopPropagation();
        showOpenScreen("");
      }
    },
    true
  );

  window.addEventListener("beforeunload", (e) => {
    if (state.dirty) {
      e.preventDefault();
      e.returnValue = "";
      return "";
    }
  });

  window.addEventListener("dragover", (e) => {
    e.preventDefault();
    document.body.classList.add("mdpdf-dragover");
  });
  window.addEventListener("dragleave", (e) => {
    if (e.relatedTarget === null) {
      document.body.classList.remove("mdpdf-dragover");
    }
  });
  window.addEventListener("drop", async (e) => {
    e.preventDefault();
    document.body.classList.remove("mdpdf-dragover");
    const file = e.dataTransfer?.files?.[0];
    if (file) {
      await openBrowserFile(file);
    }
  });

  if (navigator.windowControlsOverlay) {
    const syncWco = () => {
      document.documentElement.classList.toggle(
        "mdpdf-wco",
        Boolean(navigator.windowControlsOverlay.visible)
      );
    };
    navigator.windowControlsOverlay.addEventListener("geometrychange", syncWco);
    syncWco();
  }

  window.__mdPdf = {
    state,
    openNativeFile,
    openBrowserFile,
    saveInPlace,
    saveAs,
    promptSaveAs,
    showOpenScreen,
    app,
  };

  // Prefer launcher's pre-granted file from `/_mdpdf/init`, else `?file=`.
  const params = new URLSearchParams(window.location.search);
  const queryFile = params.get("file");
  if (queryFile) {
    await openNativeFile(queryFile);
    return;
  }

  try {
    const resp = await fetch("/_mdpdf/init");
    if (resp.ok) {
      const init = await resp.json();
      if (init?.file && init?.token) {
        await openGrantedFile({
          path: init.file,
          token: init.token,
          etag: init.etag,
          size: init.size,
          mtimeMs: init.mtimeMs,
          mode: init.mode,
        });
        return;
      }
      if (init?.file) {
        await openNativeFile(init.file);
        return;
      }
    }
  } catch {}

  showOpenScreen("");
}

bootstrap();
