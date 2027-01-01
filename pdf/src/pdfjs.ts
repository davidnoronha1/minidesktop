// The glue to pdf.js's own viewer, which runs in the same page.

// @ts-expect-error served from the vendored pdf.js, not bundled
import { AnnotationEditorType, PDFDataRangeTransport } from "/build/pdf.mjs";
import { signal } from "@aerogel/ui/signals";
import { fileName, fileUrl, type LaunchFile } from "../../md-shared/ui/files";
import { dirty } from "./state";

const RANGE_CHUNK_SIZE = 256 * 1024;

/** pdf.js's PDFViewerApplication, once it has started. */
export let app: any = null;
export const activePage = signal<{ pdf: any; number: number; count: number } | null>(null);

export const toolsOpen = signal(false);

export function toggleTools() {
  if (toolsOpen.value) {
    app.findBar?.close();
    app.secondaryToolbar?.close();
    app.viewsManager?.close();
    if (app.pdfViewer.annotationEditorMode > AnnotationEditorType.NONE) {
      app.pdfViewer.annotationEditorMode = { mode: AnnotationEditorType.NONE };
    }
  }
  toolsOpen.value = !toolsOpen.value;
}

export async function ready() {
  while (!app) await new Promise((r) => setTimeout(r, 10));
  await app.initializedPromise;
}

document.addEventListener("webviewerloaded", () => {
  const options = (window as any).PDFViewerApplicationOptions;
  for (const [name, value] of Object.entries({
    defaultUrl: "",
    sidebarViewOnLoad: 0,
    workerSrc: "./build/pdf.worker.mjs",
    sandboxBundleSrc: "./build/pdf.sandbox.mjs",
    rendererSrc: "./build/pdf.renderer.mjs",
    // The build puts pdf.js's web/ files at the root. Without wasmUrl, scripts in PDFs do not run.
    cMapUrl: "/cmaps/",
    iccUrl: "/iccs/",
    standardFontDataUrl: "/standard_fonts/",
    wasmUrl: "/wasm/",
    disableAutoFetch: true,
    disableStream: true,
    enableSignatureEditor: true,
    enableHighlightFloatingButton: true,
    enableComment: true,
    enableAltTextModelDownload: false,
    enableGuessAltText: false,
  })) {
    options?.set(name, value);
  }
});

/** Reads the file as pdf.js asks for it, so that large files load by range. */
class FileTransport extends PDFDataRangeTransport {
  declare onDataRange: (begin: number, chunk: Uint8Array) => void;
  private aborted = false;
  constructor(private file: File) {
    super(file.size, null, false, file.name);
  }

  async requestDataRange(begin: number, end: number) {
    try {
      const chunk = await this.file.slice(begin, end).arrayBuffer();
      if (!this.aborted) this.onDataRange(begin, new Uint8Array(chunk));
    } catch (err) {
      console.error("md-pdf: read failed (the file may have changed on disk):", err);
    }
  }

  abort() {
    this.aborted = true;
  }
}

export async function load(file: File | LaunchFile) {
  toolsOpen.value = false;
  const local = file instanceof File;
  await app.open({
    ...(local ? { range: new FileTransport(file) } : { url: fileUrl(file) }),
    length: file.size,
    rangeChunkSize: RANGE_CHUNK_SIZE,
    disableAutoFetch: true,
    disableStream: true,
    originalUrl: "md-pdf://" + encodeURIComponent(local ? file.name : fileName(file)),
  });
  enableSaveButtons();
}

/** The document with its annotations. */
export async function documentBytes(): Promise<Uint8Array<ArrayBuffer>> {
  app.pdfViewer?._layerProperties?.annotationEditorUIManager?.endCurrentEditing();
  await app.pdfScriptingManager?.dispatchWillSave?.();
  return app.pdfDocument.saveDocument(app.externalServices?.printToPDF);
}

export function markClean() {
  dirty.value = false;
  app.pdfDocument?.annotationStorage?.resetModified?.();
}

// pdf.js disables its save buttons until the whole file is loaded, which with ranges may be never.
function enableSaveButtons() {
  for (const id of ["downloadButton", "secondaryDownload"]) {
    const button = document.getElementById(id) as HTMLButtonElement | null;
    if (button) button.disabled = button.hidden = false;
  }
}

const EDITOR_PREFIX = "pdfjs_internal_editor_";
const USER_EVENT = /^(input|change|blur|focusout|select|click|dblclick|key|pointer|mouse|paste|cut|drop)/;

/**
 * Whether the user made the latest change. Scripts inside a PDF also change form fields, and
 * pdf.js stores those again when it draws a page, but neither happens during an input event.
 */
function changedByUser(storage: any): boolean {
  for (const [key] of storage) if (key.startsWith(EDITOR_PREFIX)) return true;
  return USER_EVENT.test(window.event?.type ?? "");
}

function watchAnnotations(pdfDocument: any) {
  const storage = pdfDocument?.annotationStorage;
  if (!storage) return;
  storage.onSetModified = () => {
    // A script's own changes are not unsaved work. Resetting lets the user's next edit report itself.
    if (!dirty.value && !changedByUser(storage)) return storage.resetModified();
    dirty.value = true;
    enableSaveButtons();
  };
  storage.onResetModified = () => {
    dirty.value = false;
  };
}

/** Waits for pdf.js, and puts `save` behind its save and download commands. */
export async function connect(save: () => void) {
  const viewer = window as any;
  while (!viewer.PDFViewerApplication) await new Promise((r) => setTimeout(r, 10));
  app = viewer.PDFViewerApplication;
  await app.initializedPromise;

  app.setTitle = () => {};
  app._hasChanges = () => dirty.value;
  app._initializeAnnotationStorageCallbacks = (pdfDocument: any) => {
    if (pdfDocument === app.pdfDocument) watchAnnotations(pdfDocument);
  };
  app.downloadOrSave = app.save = app.download = save;
  if (app.downloadManager) app.downloadManager.download = save;
  app.eventBus.on("documentloaded", ({ source }: any) => {
    watchAnnotations(source?.pdfDocument || app.pdfDocument);
    enableSaveButtons();
  });
  const updatePage = () => {
    const pdf = app.pdfDocument;
    if (!pdf) return;
    activePage.value = { pdf, number: app.pdfViewer.currentPageNumber, count: pdf.numPages };
  };
  app.eventBus.on("pagesinit", updatePage);
  app.eventBus.on("pagechanging", updatePage);
  app.eventBus.on("pagesedited", updatePage);
  app.eventBus.on("pagesdestroy", () => (activePage.value = null));
}
