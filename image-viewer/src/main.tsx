// md-image-viewer: an image viewer that also shows how an image looks as a wallpaper.

import { launchFiles } from "../../md-shared/ui/files";
import { render } from "preact";
import { App } from "../../ui/image-viewer/App";
import { openLaunchFiles } from "./open";

render(<App />, document.getElementById("app")!);

const files = launchFiles();
if (files.length) openLaunchFiles(files);
