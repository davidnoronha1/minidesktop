import { neutralButton } from "../../controlStyles";
import { Button, Separator, Text, TextField } from "@radix-ui/themes";
import { Crop, Maximize } from "lucide-preact";
import { ControlBar, ToolButton, viewerIcons } from "../../ViewerControls";
import { show } from "../../../image-viewer/src/state";
import type { ZoomPan } from "../../../image-viewer/src/components/useZoomPan";

const Zoom = ({ zoom }: { zoom: ZoomPan }) => (
  <>
    <Button id="btn-fit" {...neutralButton} title="Fit to window (f)" onClick={zoom.fit}>
      Fit
    </Button>
    <Button id="btn-actual" {...neutralButton} title="100% (1)" onClick={zoom.actual}>
      100%
    </Button>
    <ToolButton id="btn-zoom-out" icon={viewerIcons.zoomOut} label="Zoom out" title="Zoom out (−)" onClick={zoom.zoomOut} />
    <ToolButton id="btn-zoom-in" icon={viewerIcons.zoomIn} label="Zoom in" title="Zoom in (+)" onClick={zoom.zoomIn} />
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
  <ControlBar>
    <Zoom zoom={zoom} />
    <Button id="btn-fullscreen" {...neutralButton} title="Full screen (Shift+F)" onClick={onFullscreen}>
      <Maximize />
      Full screen
    </Button>
    <Separator orientation="vertical" />
    <Button
      id="btn-crop"
      {...neutralButton}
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
  </ControlBar>
);
