// md-wallpaper: an image viewer that also shows how an image looks as a wallpaper.

import { launchFiles } from "../../viewers/files";
import { render } from "preact";
import { App } from "./App";
import { openLaunchFiles } from "./open";
import "./page.css";

render(<App />, document.getElementById("app")!);

const files = launchFiles();
if (files.length) openLaunchFiles(files);
