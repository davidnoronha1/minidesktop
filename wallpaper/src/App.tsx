import { DesktopTheme } from "../../ui/DesktopTheme";
import { LucideProvider } from "lucide-preact";
import { AppHeader } from "./components/AppHeader";
import { DropHint } from "./components/DropHint";
import { StartView } from "./components/StartView";
import { ThumbGrid } from "./components/ThumbGrid";
import { ViewerView } from "./components/ViewerView";
import { WallpaperView } from "./components/WallpaperView";

export const App = () => (
  <DesktopTheme>
    <LucideProvider size={16}>
      <AppHeader />
      <StartView />
      <ThumbGrid />
      <ViewerView />
      <WallpaperView />
      <DropHint />
    </LucideProvider>
  </DesktopTheme>
);
