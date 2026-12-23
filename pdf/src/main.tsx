// md-pdf: pdf.js inside an installed web app. No server: files are File System Access handles
// (from the launch queue, the file picker, drag and drop, or the recent list), read with
// File.slice() for range loading and saved in place with createWritable().

import "@md/ui/tokens.css";
import "@md/ui/ui.css";
import "./md-pdf.css";

import { Button, Modal, StartCard, TitleBar, Toast } from "@md/ui";
import { ensurePermission, idbStore, writeFile } from "@md/ui/storage";
import { render } from "preact";
// @ts-expect-error vendored pdf.js module left external at build time
import { PDFDataRangeTransport } from "./build/pdf.mjs";

const RANGE_CHUNK_SIZE = 256 * 1024;
const RECENT_LIMIT = 10;
const PDF_TYPES = [{ description: "PDF documents", accept: { "application/pdf": [".pdf"] } }];

interface PdfState {
  app: any;
  handle: FileSystemFileHandle | null;
  name: string;
  baseline: { size: number; lastModified: number } | null;
  dirty: boolean;
  busy: boolean;
}

const state: PdfState = {
  app: null,
  handle: null,
  name: "",
  baseline: null,
  dirty: false,
  busy: false,
};

const ui: {
  toast: { message: string; kind: "ok" | "err"; show: boolean };
  modal: { title: string; message: string; buttons: any[]; onChoose: (id: string) => void } | null;
  open: {
    visible: boolean;
    error: string;
    recent: Array<{ name: string; open: () => void }>;
    folder: { name: string; items: Array<{ name: string; open: () => void }> } | null;
  };
} = {
  toast: { message: "", kind: "ok", show: false },
  modal: null,
  open: { visible: false, error: "", recent: [], folder: null },
};

let toastTimer: any = null;
function showToast(message: string, kind: "ok" | "err" = "ok", durationMs = 2400) {
  ui.toast = { message, kind, show: true };
  renderUI();
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => {
    ui.toast = { ...ui.toast, show: false };
    renderUI();
  }, durationMs);
}

const errorText = (err: any) => err?.message || String(err);
const windowTitle = () => (state.name ? `${state.dirty ? "• " : ""}${state.name}` : "md-pdf");

function updateTitle() {
  document.title = windowTitle();
  renderUI();
}

function enableSaveButtons() {
  for (const id of ["downloadButton", "secondaryDownload"]) {
    const el = document.getElementById(id) as HTMLButtonElement | null;
    if (el) {
      el.disabled = false;
      el.hidden = false;
    }
  }
}

function showModal({ title, message, buttons }: { title: string; message: string; buttons: any[] }): Promise<string> {
  return new Promise((resolve) => {
    const onChoose = (id: string) => {
      ui.modal = null;
      renderUI();
      resolve(id);
    };
    ui.modal = { title, message, buttons, onChoose };
    renderUI();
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
// IndexedDB: recent files
// ---------------------------------------------------------------------------

const db = idbStore("md-pdf", "kv");

async function getRecent(): Promise<Array<{ handle: FileSystemFileHandle; name: string; opened: number }>> {
  try {
    const list = await db("readonly", (s) => s.get("recent"));
    return Array.isArray(list) ? list : [];
  } catch {
    return [];
  }
}

async function addRecent(handle: FileSystemFileHandle) {
  const kept = [];
  for (const entry of await getRecent()) {
    try {
      if (!(await entry.handle.isSameEntry(handle))) kept.push(entry);
    } catch {}
  }
  kept.unshift({ handle, name: handle.name, opened: Date.now() });
  await db("readwrite", (s) => s.put(kept.slice(0, RECENT_LIMIT), "recent"));
}

// ---------------------------------------------------------------------------
// Components: title bar and open screen
// ---------------------------------------------------------------------------

function FileList({ id, items }: { id: string; items: Array<{ name: string; open: () => void }> }) {
  return (
    <ul id={id} class="mdpdf-recent-list">
      {items.map((item) => (
        <li key={item.name}>
          <button type="button" title={item.name} onClick={item.open}>
            {item.name}
          </button>
        </li>
      ))}
    </ul>
  );
}

function chooseDirectoryInput(e: any) {
  const input = e.currentTarget as HTMLInputElement;
  const files = [...(input.files ?? [])];
  input.value = "";
  if (files.length) showFolderFromFiles(files);
}

function OpenScreen({ visible, error, recent, folder }: typeof ui.open) {
  return (
    <div id="mdpdf-open-screen" class={visible ? "" : "hidden"}>
      <StartCard
        title="md-pdf"
        subtitle="PDF viewer & annotator. Saves straight back to the file."
        icon={<img src="/icon.svg" alt="" class="mdpdf-icon" />}
        error={
          <div id="mdpdf-open-error" class={error ? "mdpdf-error" : "mdpdf-error hidden"}>
            {error}
          </div>
        }
      >
        <div id="mdpdf-start-panel" class={folder ? "hidden" : ""}>
          <div class="mdpdf-actions">
            <Button id="mdpdf-choose-btn" variant="primary" onClick={pickAndOpen}>
              Open file…
            </Button>
            <Button id="mdpdf-folder-btn" onClick={pickFolder}>
              Open folder…
            </Button>
            <Button
              id="mdpdf-browse-btn"
              onClick={() => document.getElementById("mdpdf-dir-input")?.click()}
            >
              Browse folder (read-only)
            </Button>
            <input
              id="mdpdf-dir-input"
              type="file"
              {...({ webkitdirectory: true } as any)}
              hidden
              onChange={chooseDirectoryInput}
            />
          </div>
          <p class="mdpdf-hint">or drop a PDF or a folder anywhere in this window</p>
          {recent.length > 0 && (
            <div class="ui-start-card__recents" id="mdpdf-recent-section">
              <h2 class="ui-start-card__recents-title">Recent</h2>
              <FileList id="mdpdf-recent-list" items={recent} />
            </div>
          )}
        </div>
        <div id="mdpdf-folder-panel" class={folder ? "" : "hidden"}>
          <div class="mdpdf-actions">
            <Button id="mdpdf-back-btn" onClick={backFromFolder}>
              Back
            </Button>
            <span id="mdpdf-folder-name">{folder?.name}</span>
          </div>
          <FileList id="mdpdf-folder-list" items={folder?.items ?? []} />
          <p id="mdpdf-folder-empty" class={folder?.items.length === 0 ? "mdpdf-hint" : "mdpdf-hint hidden"}>
            No PDF files in this folder.
          </p>
        </div>
      </StartCard>
    </div>
  );
}

function App() {
  const open = Boolean(state.name);
  return (
    <>
      <TitleBar
        title={windowTitle()}
        start={
          open && (
            <Button id="mdpdf-close-btn" variant="ghost" title="Close file" onClick={closeDocument}>
              ← Close file
            </Button>
          )
        }
      />
      <OpenScreen {...ui.open} />
      {ui.modal && <Modal {...ui.modal} />}
      <Toast id="mdpdf-toast" {...ui.toast} />
    </>
  );
}

const uiRoot = document.createElement("div");
uiRoot.id = "mdpdf-ui";
function renderUI() {
  if (!uiRoot.isConnected) document.body.prepend(uiRoot);
  render(<App />, uiRoot);
}

async function showOpenScreen(errorMsg = "") {
  const recent = (await getRecent()).map((entry) => ({
    name: entry.name,
    open: () => openFromHandle(entry.handle),
  }));
  ui.open = { visible: true, error: errorMsg, recent, folder: null };
  renderUI();
}

async function showFolder(dirHandle: FileSystemDirectoryHandle) {
  const pdfs: FileSystemFileHandle[] = [];
  try {
    if (!(await ensurePermission(dirHandle, "read"))) {
      throw new Error(`Permission to read ${dirHandle.name} was not granted`);
    }
    for await (const entry of (dirHandle as any).values()) {
      if (entry.kind === "file" && /\.pdf$/i.test(entry.name)) pdfs.push(entry);
    }
  } catch (err) {
    await showOpenScreen(`Could not read ${dirHandle.name}: ${errorText(err)}`);
    return;
  }
  showFolderList(
    dirHandle.name,
    pdfs.map((entry) => ({ name: entry.name, open: () => openFromHandle(entry) })),
  );
}

function showFolderList(folderName: string, items: Array<{ name: string; open: () => void }>) {
  items.sort((a, b) => a.name.localeCompare(b.name));
  ui.open = { ...ui.open, visible: true, error: "", folder: { name: folderName, items } };
  renderUI();
}

function showFolderFromFiles(files: File[]) {
  const folderName = files[0].webkitRelativePath.split("/")[0] || "folder";
  const items = files
    .filter((f) => f.webkitRelativePath.split("/").length === 2 && /\.pdf$/i.test(f.name))
    .map((file) => ({ name: file.name, open: () => openDocument(null, file) }));
  showFolderList(folderName, items);
}

async function pickFolder() {
  let dirHandle: FileSystemDirectoryHandle;
  try {
    dirHandle = await (window as any).showDirectoryPicker({ mode: "read" });
  } catch (err: any) {
    if (err.name !== "AbortError") {
      await showOpenScreen(`${errorText(err)}. Use "Browse folder (read-only)" for this folder.`);
    }
    return;
  }
  await showFolder(dirHandle);
}

function backFromFolder() {
  if (state.app?.pdfDocument) {
    hideOpenScreen();
  } else {
    ui.open = { ...ui.open, folder: null };
    renderUI();
  }
}

function hideOpenScreen() {
  ui.open = { ...ui.open, visible: false };
  renderUI();
}

// ---------------------------------------------------------------------------
// Opening
// ---------------------------------------------------------------------------

class FileSliceRangeTransport extends PDFDataRangeTransport {
  declare onDataRange: (begin: number, chunk: Uint8Array) => void;
  private _file: File;
  private _aborted = false;
  constructor(file: File) {
    super(file.size, null, false, file.name);
    this._file = file;
  }

  requestDataRange(begin: number, end: number) {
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

async function fileFromHandle(handle: FileSystemFileHandle) {
  if (!(await ensurePermission(handle, "read")))
    throw new Error(`Permission to read ${handle.name} was not granted`);
  return handle.getFile();
}

async function openDocument(handle: FileSystemFileHandle | null, file: File, { discard = false } = {}) {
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

async function openFromHandle(handle: FileSystemFileHandle, options?: { discard?: boolean }) {
  try {
    return await openDocument(handle, await fileFromHandle(handle), options);
  } catch (err: any) {
    await showOpenScreen(
      err.name === "NotFoundError"
        ? `Could not open ${handle.name}. Chromium cannot open a file through a symbolic link; open the original.`
        : errorText(err),
    );
    return false;
  }
}

async function pickAndOpen() {
  let handle: FileSystemFileHandle;
  try {
    [handle] = await (window as any).showOpenFilePicker({ types: PDF_TYPES, multiple: false });
  } catch (err: any) {
    if (err.name !== "AbortError") await showOpenScreen(errorText(err));
    return;
  }
  await openFromHandle(handle);
}

async function closeDocument() {
  if (state.busy) {
    showToast("A save is still in progress", "err", 4500);
    return false;
  }
  if (state.dirty && !(await confirmDiscard())) return false;
  state.dirty = false;
  await state.app.close();
  state.handle = null;
  state.name = "";
  state.baseline = null;
  updateTitle();
  await showOpenScreen("");
  return true;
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

async function diskVersion(handle: FileSystemFileHandle) {
  const file = await handle.getFile();
  return { size: file.size, lastModified: file.lastModified };
}

const sameVersion = (a: { size: number; lastModified: number }, b: { size: number; lastModified: number }) =>
  a.size === b.size && a.lastModified === b.lastModified;

function markClean() {
  state.dirty = false;
  state.app?.pdfDocument?.annotationStorage?.resetModified?.();
  updateTitle();
}

async function commit(handle: FileSystemFileHandle) {
  const bytes = await collectSavedPdfBytes();
  await writeFile(handle, bytes);
  state.baseline = await diskVersion(handle);
  markClean();
  showToast(`Saved ${state.name}`, "ok", 1800);
  return true;
}

async function save(): Promise<boolean> {
  if (!state.app?.pdfDocument) return false;
  if (state.busy) {
    showToast("A save is already in progress (answer the permission prompt first)", "err", 4500);
    return false;
  }
  if (!state.handle) return saveAs();
  state.busy = true;
  let conflict = false;
  try {
    if (!(await ensurePermission(state.handle, "readwrite"))) {
      showToast("Write permission was not granted; nothing was saved", "err", 4500);
      return false;
    }
    if (!state.baseline || !sameVersion(await diskVersion(state.handle), state.baseline)) {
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
  if (choice === "overwrite" && state.handle) {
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
  if (choice === "reload" && state.handle) return openFromHandle(state.handle, { discard: true });
  if (choice === "saveas") return saveAs();
  return false;
}

async function saveAs() {
  if (!state.app?.pdfDocument || state.busy) return false;
  state.busy = true;
  try {
    const suggestedName = state.name.replace(/\.pdf$/i, "") + "-annotated.pdf";
    let handle: FileSystemFileHandle;
    try {
      handle = await (window as any).showSaveFilePicker({ suggestedName, types: PDF_TYPES });
    } catch (err: any) {
      if (err.name === "AbortError") return false;
      throw err;
    }
    await writeFile(handle, await collectSavedPdfBytes());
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
  const opts = (window as any).PDFViewerApplicationOptions;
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

if ("serviceWorker" in navigator) {
  navigator.serviceWorker
    .register("/sw.js")
    .catch((err) => console.error("md-pdf: service worker failed", err));
}

if ("launchQueue" in window) {
  (window as any).launchQueue.setConsumer(async (params: any) => {
    const handle = params.files?.[0];
    if (!handle) {
      await showOpenScreen("");
      return;
    }
    await openFromHandle(handle);
  });
}

function attachAnnotationListeners(pdfDocument: any) {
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
  renderUI();
  while (!(window as any).PDFViewerApplication) {
    await new Promise((r) => setTimeout(r, 10));
  }
  const app = (window as any).PDFViewerApplication;
  state.app = app;
  await app.initializedPromise;

  app.setTitle = updateTitle;
  app._hasChanges = () => state.dirty;
  app._initializeAnnotationStorageCallbacks = (pdfDocument: any) => {
    if (pdfDocument === app.pdfDocument) attachAnnotationListeners(pdfDocument);
  };

  app.downloadOrSave = save;
  app.save = save;
  app.download = save;
  if (app.downloadManager) app.downloadManager.download = save;

  app.eventBus.on("documentloaded", ({ source }: any) => {
    attachAnnotationListeners(source?.pdfDocument || app.pdfDocument);
    enableSaveButtons();
    updateTitle();
  });
  app.eventBus.on("annotationeditorstateschanged", updateTitle);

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
    true,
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
  window.addEventListener(
    "drop",
    async (e) => {
      e.preventDefault();
      e.stopPropagation();
      document.body.classList.remove("mdpdf-dragover");
      const item = [...(e.dataTransfer?.items ?? [])].find((i) => i.kind === "file");
      if (!item) return;
      let handle: any = null;
      if ((item as any).getAsFileSystemHandle) {
        try {
          handle = await (item as any).getAsFileSystemHandle();
        } catch {}
      }
      if (handle?.kind === "directory") {
        await showFolder(handle);
        return;
      }
      if (handle?.kind === "file") {
        await openFromHandle(handle);
        return;
      }
      const file = e.dataTransfer!.files[0];
      if (!file || !/\.pdf$/i.test(file.name)) {
        await showOpenScreen(`${file?.name ?? "That item"} is not a PDF`);
        return;
      }
      await openDocument(null, file);
    },
    true,
  );

  (window as any).__mdPdf = { state };

  setTimeout(() => {
    if (!state.app.pdfDocument && !state.name) showOpenScreen("");
  }, 1500);
}

bootstrap();
