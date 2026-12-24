import { Button, IconButton, Separator, Text, TextField } from "@radix-ui/themes";
import { ArrowLeft, ChevronLeft, ChevronRight, Crop, Maximize, Minus, Plus } from "lucide-preact";
import { index, items, show, step } from "../state";
import type { ZoomPan } from "./useZoomPan";
import { ViewBar } from "./View";

const Navigation = () => (
  <>
    <Button id="btn-to-grid" variant="soft" color="gray" title="Library (Esc)" onClick={() => show("grid")}>
      <ArrowLeft />
      Library
    </Button>
    <IconButton
      id="btn-prev"
      variant="soft"
      color="gray"
      title="Previous (←)"
      disabled={index.value <= 0}
      onClick={() => step(-1)}
    >
      <ChevronLeft />
    </IconButton>
    <IconButton
      id="btn-next"
      variant="soft"
      color="gray"
      title="Next (→)"
      disabled={index.value >= items.value.length - 1}
      onClick={() => step(1)}
    >
      <ChevronRight />
    </IconButton>
  </>
);

const Zoom = ({ zoom }: { zoom: ZoomPan }) => (
  <>
    <Button id="btn-fit" variant="soft" color="gray" title="Fit to window (f)" onClick={zoom.fit}>
      Fit
    </Button>
    <Button id="btn-actual" variant="soft" color="gray" title="100% (1)" onClick={zoom.actual}>
      100%
    </Button>
    <IconButton id="btn-zoom-out" variant="soft" color="gray" title="Zoom out (−)" onClick={zoom.zoomOut}>
      <Minus />
    </IconButton>
    <IconButton id="btn-zoom-in" variant="soft" color="gray" title="Zoom in (+)" onClick={zoom.zoomIn}>
      <Plus />
    </IconButton>
    <TextField.Root
      id="zoom-input"
      type="number"
      min="1"
      max="3200"
      step="10"
      title="Zoom (%)"
      aria-label="Zoom percent"
      style={{ width: 84 }}
      value={zoom.percent}
      // preact/compat turns onChange of a text or number input into onInput; the capture form it leaves alone.
      onChangeCapture={(e) => zoom.setPercent(Number(e.currentTarget.value))}
    >
      <TextField.Slot side="right">%</TextField.Slot>
    </TextField.Root>
  </>
);

interface ViewerBarProps {
  zoom: ZoomPan;
  info: string;
  onFullscreen: () => void;
  onCrop: () => void;
  onSaveCrop: () => void;
}

export const ViewerBar = ({ zoom, info, onFullscreen, onCrop, onSaveCrop }: ViewerBarProps) => (
  <ViewBar>
    <Navigation />
    <Separator orientation="vertical" />
    <Zoom zoom={zoom} />
    <Button id="btn-fullscreen" variant="soft" color="gray" title="Full screen (Shift+F)" onClick={onFullscreen}>
      <Maximize />
      Full screen
    </Button>
    <Separator orientation="vertical" />
    <Button
      id="btn-crop"
      variant="soft"
      color="gray"
      title="Frame part of the image for this screen (c)"
      aria-pressed={zoom.cropping}
      onClick={onCrop}
    >
      <Crop />
      {zoom.cropping ? "Cancel crop" : "Crop to screen"}
    </Button>
    {zoom.cropping && (
      <Button id="btn-save-crop" onClick={onSaveCrop}>
        Save crop…
      </Button>
    )}
    <Button id="btn-to-wallpaper" title="Wallpaper layouts (w)" onClick={() => show("wallpaper")}>
      Wallpaper layouts
    </Button>
    <Text id="viewer-info" size="1" color="gray" ml="auto">
      {info}
    </Text>
  </ViewBar>
);
