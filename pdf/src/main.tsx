// md-pdf: pdf.js in the shared Aerogel daemon.

import { launchFiles } from "../../md-shared/ui/files";
import { render } from "preact";
import { App } from "../../ui/pdf/App";
import { openLaunchFile, pickFile, showStart } from "./open";
import { app, connect, toolsOpen } from "./pdfjs";
import { save, saveAs } from "./save";
import { dirty, name } from "./state";
import "../../ui/pdf/page.css";

const root = document.createElement("div");
root.id = "mdpdf-ui";
document.body.prepend(root);
render(<App container={root} />, root);

const [file] = launchFiles();
const connected = connect(save);
if (file) void connected.then(() => openLaunchFile(file));
else void showStart();

// Captured, before pdf.js's own shortcuts.
window.addEventListener(
  "keydown",
  (e) => {
    if (!(e.ctrlKey || e.metaKey)) return;
    const key = e.key.toLowerCase();
    if (key === "f" && app?.pdfDocument) toolsOpen.value = true;
    if (key === "g" && e.altKey && app?.pdfDocument) {
      e.preventDefault();
      e.stopPropagation();
      toolsOpen.value = true;
      requestAnimationFrame(() => document.querySelector<HTMLInputElement>("#mdpdf-page")?.select());
      return;
    }
    const action = key === "s" ? (e.shiftKey ? saveAs : save) : key === "o" && !e.shiftKey ? pickFile : null;
    if (!action) return;
    e.preventDefault();
    e.stopPropagation();
    action();
  },
  true,
);

window.addEventListener("beforeunload", (e) => {
  if (dirty.value) e.preventDefault();
});

// For the tests.
(window as any).__mdPdf = {
  state: {
    get app() {
      return app;
    },
    get name() {
      return name.value;
    },
    get dirty() {
      return dirty.value;
    },
  },
};
