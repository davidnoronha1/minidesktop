// Opening and closing files and folders. Files are File System Access handles (from the launch
// queue, a picker, a drop or the recent list), except in a folder that was browsed read-only.

import { ensurePermission } from "@aerogel/ui/storage";
import { app, load, ready } from "./pdfjs";
import { addRecent, getRecent } from "./recent";
import { ask, dirty, doc, errorText, type ListedFile, name, showToast, start } from "./state";

export const PDF_TYPES = [{ description: "PDF documents", accept: { "application/pdf": [".pdf"] } }];
const isPdf = (file: { name: string }) => /\.pdf$/i.test(file.name);

export async function showStart(error = "") {
  const recent = (await getRecent()).map(({ name, handle }) => ({ name, open: () => openHandle(handle) }));
  start.value = { error, recent, folder: null };
}

async function mayDiscard() {
  if (!dirty.value) return true;
  const answer = await ask({
    title: "Discard unsaved changes?",
    message: `${name.value} has annotations that were not saved.`,
    answers: ["Discard changes"],
  });
  return answer !== "";
}

async function openFile(handle: FileSystemFileHandle | null, file: File, discard = false) {
  if (!discard && !(await mayDiscard())) return;
  await ready();
  Object.assign(doc, { handle, baseline: file });
  name.value = file.name;
  dirty.value = false;
  try {
    await load(file);
  } catch (err) {
    return showStart(`Could not open ${file.name}: ${errorText(err)}`);
  }
  start.value = null;
  if (handle) addRecent(handle).catch(() => {});
}

export async function openHandle(handle: FileSystemFileHandle, { discard = false } = {}) {
  try {
    if (!(await ensurePermission(handle, "read"))) {
      throw new Error(`Permission to read ${handle.name} was not granted`);
    }
    await openFile(handle, await handle.getFile(), discard);
  } catch (err: any) {
    await showStart(
      err.name === "NotFoundError"
        ? `Could not open ${handle.name}. Chromium cannot open a file through a symbolic link; open the original.`
        : errorText(err),
    );
  }
}

export async function pickFile() {
  try {
    const [handle] = await (window as any).showOpenFilePicker({ types: PDF_TYPES, multiple: false });
    await openHandle(handle);
  } catch (err: any) {
    if (err.name !== "AbortError") await showStart(errorText(err));
  }
}

function showFolder(folder: string, files: ListedFile[]) {
  files.sort((a, b) => a.name.localeCompare(b.name));
  start.value = { recent: start.value?.recent ?? [], error: "", folder: { name: folder, files } };
}

async function openFolder(folder: FileSystemDirectoryHandle) {
  try {
    if (!(await ensurePermission(folder, "read"))) {
      throw new Error(`Permission to read ${folder.name} was not granted`);
    }
    const files: ListedFile[] = [];
    for await (const entry of (folder as any).values()) {
      if (entry.kind === "file" && isPdf(entry)) files.push({ name: entry.name, open: () => openHandle(entry) });
    }
    showFolder(folder.name, files);
  } catch (err) {
    await showStart(`Could not read ${folder.name}: ${errorText(err)}`);
  }
}

export async function pickFolder() {
  try {
    await openFolder(await (window as any).showDirectoryPicker({ mode: "read" }));
  } catch (err: any) {
    if (err.name !== "AbortError") {
      await showStart(`${errorText(err)}. Use "Browse folder (read-only)" for this folder.`);
    }
  }
}

/** The files of an <input webkitdirectory>, which works for the folders Chromium's picker refuses. */
export function browseFolder(files: File[]) {
  if (!files.length) return;
  const listed = files
    .filter((file) => file.webkitRelativePath.split("/").length === 2 && isPdf(file))
    .map((file) => ({ name: file.name, open: () => void openFile(null, file) }));
  showFolder(files[0].webkitRelativePath.split("/")[0] || "folder", listed);
}

export function leaveFolder() {
  start.value = app?.pdfDocument ? null : { ...start.value!, folder: null };
}

export async function openDropped(data: DataTransfer) {
  const item: any = [...data.items].find((i) => i.kind === "file");
  if (!item) return;
  const file = data.files[0];
  const handle = await item.getAsFileSystemHandle?.().catch(() => null);
  if (handle?.kind === "directory") await openFolder(handle);
  else if (handle?.kind === "file") await openHandle(handle);
  else if (file && isPdf(file)) await openFile(null, file);
  else await showStart(`${file?.name ?? "That item"} is not a PDF`);
}

export async function closeFile() {
  if (doc.saving) return showToast("A save is still in progress", true);
  if (!(await mayDiscard())) return;
  dirty.value = false;
  await app.close();
  Object.assign(doc, { handle: null, baseline: null });
  name.value = "";
  await showStart();
}
