// md-pdf: pdf.js in an installed web app. There is no server: files are read with File.slice()
// and saved in place through the File System Access API.

import { render } from "preact";
import { App } from "./App";
import { openHandle, pickFile, showStart } from "./open";
import { app, connect } from "./pdfjs";
import { save, saveAs } from "./save";
import { dirty, name } from "./state";
import "./page.css";

const root = document.createElement("div");
root.id = "mdpdf-ui";
document.body.prepend(root);
render(<App container={root} />, root);

navigator.serviceWorker
  ?.register("/sw.js")
  .catch((err) => console.error("md-pdf: service worker failed", err));

(window as any).launchQueue?.setConsumer(({ files }: any) => (files?.[0] ? openHandle(files[0]) : showStart()));

// Captured, before pdf.js's own shortcuts.
window.addEventListener(
  "keydown",
  (e) => {
    if (!(e.ctrlKey || e.metaKey)) return;
    const key = e.key.toLowerCase();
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

connect(save).then(() => {
  // Later, as a file from the launch queue may still be on its way.
  setTimeout(() => {
    if (!app.pdfDocument && !name.value) showStart();
  }, 1500);
});
