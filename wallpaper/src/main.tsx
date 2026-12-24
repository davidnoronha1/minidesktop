// md-wallpaper: an image viewer that also shows how an image looks as a wallpaper.

import { render } from "preact";
import { App } from "./App";
import { openFiles } from "./open";
import "./page.css";

render(<App />, document.getElementById("app")!);

// Files the installed app was opened with.
(window as any).launchQueue?.setConsumer(({ files }: any) => files?.length && openFiles(files));

navigator.serviceWorker
  ?.register("/sw.js")
  .catch((err) => console.error("md-wallpaper: service worker failed", err));
