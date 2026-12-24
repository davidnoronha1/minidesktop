import { DesktopTheme } from "../DesktopTheme";
import { FileDropTarget } from "../FileDropTarget";
import { openDropped } from "../../image-viewer/src/open";
import { AppHeader } from "./components/AppHeader";
import { StartView } from "./components/StartView";
import { ThumbGrid } from "./components/ThumbGrid";
import { ViewerView } from "./components/ViewerView";
import { WallpaperView } from "./components/WallpaperView";

export const App = () => (
  <DesktopTheme layout="column" nativeControls>
    <AppHeader />
    <StartView />
    <ThumbGrid />
    <ViewerView />
    <WallpaperView />
    <FileDropTarget onDrop={openDropped} />
  </DesktopTheme>
);
