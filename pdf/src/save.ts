// Saving in place, and Save As.

import { ensurePermission, writeFile } from "@aerogel/ui/storage";
import { grantChanged, writeGrantBytes, type LaunchFile } from "../../md-shared/ui/files";
import { openHandle, PDF_TYPES, pickFile } from "./open";
import { app, documentBytes, markClean } from "./pdfjs";
import { addRecent } from "./recent";
import { ask, doc, errorText, name, showToast } from "./state";

/** Runs one save at a time, and shows what went wrong. */
async function saving(what: string, fn: () => Promise<void>) {
  doc.saving = true;
  try {
    await fn();
  } catch (err: any) {
    if (err.name !== "AbortError") showToast(`${what} failed: ${errorText(err)}`, true);
  } finally {
    doc.saving = false;
  }
}

async function writeTo(handle: FileSystemFileHandle) {
  await writeFile(handle, await documentBytes());
  doc.handle = handle;
  doc.grant = null;
  doc.baseline = await handle.getFile();
  name.value = handle.name;
  markClean();
}

async function changedOnDisk() {
  const file = await doc.handle!.getFile();
  return file.size !== doc.baseline?.size || file.lastModified !== doc.baseline.lastModified;
}

export async function save() {
  if (!app?.pdfDocument) return;
  if (doc.saving) {
    return showToast("A save is already in progress (answer the permission prompt first)", true);
  }
  const grant = doc.grant;
  if (grant) {
    if (!grant.write) return saveAs();
    let conflict = false;
    await saving("Save", async () => {
      conflict = await grantChanged(grant);
      if (conflict) return;
      conflict = !(await writeGrant(grant));
    });
    if (conflict) await resolveConflict(grant);
    return;
  }
  if (!doc.handle) return saveAs();
  let conflict = false;
  await saving("Save", async () => {
    if (!(await ensurePermission(doc.handle!, "readwrite"))) {
      throw new Error("write permission was not granted; nothing was saved");
    }
    conflict = await changedOnDisk();
    if (!conflict) await overwrite();
  });
  if (conflict) await resolveConflict();
}

async function overwrite() {
  await writeTo(doc.handle!);
  showToast(`Saved ${name.value}`);
}

async function writeGrant(grant: LaunchFile, force = false) {
  if (!(await writeGrantBytes(grant, await documentBytes(), force))) return false;
  markClean();
  showToast(`Saved ${name.value}`);
  return true;
}

async function resolveConflict(grant?: LaunchFile) {
  const handle = doc.handle;
  const answer = await ask({
    title: "File changed on disk",
    message:
      `${name.value} was modified by another program or window after you opened it. ` +
      "Choose what happens to your unsaved annotations.",
    answers: ["Save As copy…", "Reload from disk (discard mine)", "Overwrite anyway"],
  });
  if (doc.saving || doc.handle !== handle || doc.grant !== (grant ?? null)) return;
  if (answer.startsWith("Overwrite")) {
    await saving("Save", async () => {
      if (grant) await writeGrant(grant, true);
      else await overwrite();
    });
  } else if (answer.startsWith("Reload")) {
    if (grant) await pickFile({ discard: true, expectedName: name.value });
    else await openHandle(doc.handle!, { discard: true });
  } else if (answer.startsWith("Save As")) await saveAs();
}

export async function saveAs() {
  if (!app?.pdfDocument || doc.saving) return;
  await saving("Save As", async () => {
    const suggestedName = name.value.replace(/\.pdf$/i, "") + "-annotated.pdf";
    const handle = await (window as any).showSaveFilePicker({ suggestedName, types: PDF_TYPES });
    await writeTo(handle);
    addRecent(handle).catch(() => {});
    showToast(`Saved copy: ${handle.name}`);
  });
}
