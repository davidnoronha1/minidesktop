// How the image looks as a wallpaper, in each layout mode, on a screen of a chosen size.

import { neutralButton } from "../../controlStyles";
import { Badge, Button, Flex } from "@radix-ui/themes";
import { Notice } from "../../Notice";
import { ArrowLeft } from "lucide-preact";
import { useState } from "preact/hooks";
import { formatBytes } from "/imageinfo.js";
import { MODES } from "/layouts.js";
import { output } from "../../../image-viewer/src/output";
import { item as shownItem, show, step, view } from "../../../image-viewer/src/state";
import { OutputControls } from "./OutputControls";
import { Hero, ModePicker } from "./Previews";
import { type Decoded, useBitmap } from "../../../image-viewer/src/components/useBitmap";
import { useKeys } from "../../../image-viewer/src/components/useKeys";
import { ControlBar } from "../../ViewerControls";
import { View } from "./View";

const Facts = ({ item, image }: { item: any; image: Decoded }) => (
  <Flex id="meta-bar" justify="center" gap="2" wrap="wrap">
    {image.width > 0 && (
      <Badge color="gray">
        Image {image.width}×{image.height}
      </Badge>
    )}
    <Badge color="gray">{item.format.toUpperCase()}</Badge>
    {item.size > 0 && <Badge color="gray">{formatBytes(item.size)}</Badge>}
    <Badge color="gray">
      Output {output.value.w}×{output.value.h}
    </Badge>
  </Flex>
);

function warning(mode: string, { width, height, error }: Decoded) {
  if (error) return `The browser cannot decode this image (${error}), so no preview is shown.`;
  if (!width || mode === "solid_color" || mode === "tile") return "";
  const { w, h } = output.value;
  if (mode === "center") {
    return width > w || height > h ? "The image is larger than the screen, so its edges are cut off." : "";
  }
  const upscale = mode === "fit" ? Math.min(w / width, h / height) : Math.max(w / width, h / height);
  return upscale >= 1.35 ? `The image is enlarged ${upscale.toFixed(1)}×, so it may look blurry.` : "";
}

function Warning({ mode, image }: { mode: string; image: Decoded }) {
  const text = warning(mode, image);
  if (!text) return null;
  return (
    <Notice id="warning" color={image.error ? "red" : "amber"} style={{ alignSelf: "center" }}>
      {text}
    </Notice>
  );
}

export function WallpaperView() {
  const active = view.value === "wallpaper";
  const item = shownItem.value;
  const [mode, setMode] = useState("fill");
  const image = useBitmap(active ? item : null);

  useKeys(active, {
    Escape: () => show("viewer"),
    b: () => show("viewer"),
    ArrowLeft: () => step(-1),
    ArrowRight: () => step(1),
    ...Object.fromEntries(MODES.map(({ id }, i) => [i + 1, () => setMode(id)])),
  });

  return (
    <View name="wallpaper">
      <ControlBar>
        <Button id="btn-wp-back" {...neutralButton} title="Back to the image (Esc)" onClick={() => show("viewer")}>
          <ArrowLeft />
          Image
        </Button>
        <OutputControls />
      </ControlBar>
      {active && item && (
        <Flex direction="column" gap="4" p="4">
          <Hero mode={mode} image={image} />
          <Facts item={item} image={image} />
          <Warning mode={mode} image={image} />
          <ModePicker mode={mode} image={image} onPick={setMode} />
        </Flex>
      )}
    </View>
  );
}
