// The image as a wallpaper: large in the chosen mode, and small in every mode to choose from.

import { Card, Flex, Grid, Text } from "@radix-ui/themes";
import { useLayoutEffect, useRef } from "preact/hooks";
import { drawLayout, MODES } from "/layouts.js";
import { color, output } from "../../../image-viewer/src/output";
import type { Decoded } from "../../../image-viewer/src/components/useBitmap";
import styles from "./Previews.module.css";

interface ScreenProps {
  id?: string;
  className: string;
  mode: string;
  image: Decoded;
  maxWidth: number;
  maxHeight: number;
}

/** The output screen, drawn within maxWidth×maxHeight pixels; the class limits how large it shows. */
function Screen({ id, className, mode, image, maxWidth, maxHeight }: ScreenProps) {
  const canvas = useRef<HTMLCanvasElement>(null);
  const { w, h } = output.value;
  const background = color.value;
  const scale = Math.min(maxWidth / w, maxHeight / h);

  useLayoutEffect(() => {
    // Setting the size clears the canvas, so it is done with the drawing.
    canvas.current!.width = Math.max(1, Math.round(w * scale));
    canvas.current!.height = Math.max(1, Math.round(h * scale));
    drawLayout(canvas.current, mode, image, output.value, background);
  }, [mode, image, w, h, background]);

  return <canvas ref={canvas} id={id} className={`${styles.screen} ${className}`} />;
}

export function Hero({ mode, image }: { mode: string; image: Decoded }) {
  const { label, desc } = MODES.find((m) => m.id === mode)!;
  return (
    <Flex direction="column" align="center" gap="2">
      <Screen id="hero-canvas" className={styles.hero} mode={mode} image={image} maxWidth={1640} maxHeight={840} />
      <Text id="hero-mode-label" size="2">
        {label} ({desc})
      </Text>
    </Flex>
  );
}

interface ModePickerProps {
  mode: string;
  image: Decoded;
  onPick: (mode: string) => void;
}

export const ModePicker = ({ mode, image, onPick }: ModePickerProps) => (
  <Grid id="modes-grid" columns="repeat(auto-fit, minmax(130px, 1fr))" gap="3" role="group" aria-label="Layouts">
    {MODES.map(({ id, label, desc }, i) => (
      <Card key={id} asChild>
        <button
          type="button"
          className={styles.mode}
          data-mode={id}
          aria-pressed={id === mode}
          title={`${label}: ${desc} (${i + 1})`}
          onClick={() => onPick(id)}
        >
          <Flex direction="column" align="center" justify="between" gap="2" height="100%">
            <Screen className={styles.small} mode={id} image={image} maxWidth={400} maxHeight={180} />
            <Text size="2">{label}</Text>
          </Flex>
        </button>
      </Card>
    ))}
  </Grid>
);
