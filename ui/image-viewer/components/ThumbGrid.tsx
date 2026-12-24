// The library. Only cards near the viewport decode, a few at a time, and a card's canvas is freed
// again once it scrolls well away, so thousands of images stay light.

import { Card, Flex, Grid, Inset, Text } from "@radix-ui/themes";
import pLimit from "p-limit";
import { useEffect, useRef, useState } from "preact/hooks";
import { formatBytes, probeImage } from "/imageinfo.js";
import { placement } from "/layouts.js";
import { decodeBitmap, isTiff, tiffInfo } from "/tiff.js";
import { items, showImage, status } from "../../../image-viewer/src/state";
import { View } from "./View";
import styles from "./ThumbGrid.module.css";

const WIDTH = Math.round(240 * Math.min(window.devicePixelRatio || 1, 2));
const HEIGHT = WIDTH * (10 / 16);
const NEARBY = "320px 0px";
const limit = pLimit(3);

async function drawThumb(item: any, canvas: HTMLCanvasElement, signal: AbortSignal) {
  if (signal.aborted) return;
  const file = await item.getFile();
  item.size ||= file.size;
  item.dims ||= isTiff(item.name) ? await tiffInfo(item, "background") : await probeImage(file);
  const { bitmap } = await decodeBitmap(item, { maxSide: WIDTH * 2, resizeWidth: item.dims?.width > WIDTH ? WIDTH : undefined } as any);
  if (!signal.aborted) {
    canvas.width = WIDTH;
    canvas.height = HEIGHT;
    const { x, y, w, h } = placement("fill", bitmap.width, bitmap.height, WIDTH, HEIGHT);
    canvas.getContext("2d")!.drawImage(bitmap, x, y, w, h);
  }
  bitmap.close();
}

function useNearby(ref: { current: HTMLElement | null }) {
  const [nearby, setNearby] = useState(false);
  useEffect(() => {
    const observer = new IntersectionObserver((entries) => setNearby(entries.at(-1)!.isIntersecting), {
      root: ref.current!.closest("main"),
      rootMargin: NEARBY,
    });
    observer.observe(ref.current!);
    return () => observer.disconnect();
  }, []);
  return nearby;
}

function ThumbCard({ item, onOpen }: { item: any; onOpen: () => void }) {
  const card = useRef<HTMLButtonElement>(null);
  const canvas = useRef<HTMLCanvasElement>(null);
  const [state, setState] = useState<"idle" | "ready" | "failed">("idle");
  const nearby = useNearby(card);

  useEffect(() => {
    if (!nearby) return undefined;
    const abort = new AbortController();
    const el = canvas.current!;
    limit(drawThumb, item, el, abort.signal).then(
      () => abort.signal.aborted || setState("ready"),
      () => abort.signal.aborted || setState("failed"),
    );
    return () => {
      abort.abort();
      el.width = 0;
      setState((s) => (s === "failed" ? s : "idle"));
    };
  }, [nearby, item]);

  const ready = state === "ready";
  return (
    <Card asChild>
      <button ref={card} type="button" data-testid="thumb" title={item.relPath} onClick={onOpen}>
        <Inset side="top" mb="2">
          <Flex className={styles.picture} align="center" justify="center">
            <Text size="1" color="gray" data-testid="thumb-placeholder" hidden={ready}>
              {state === "failed" ? "Cannot preview" : item.format.toUpperCase()}
            </Text>
            <canvas ref={canvas} hidden={!ready} />
          </Flex>
        </Inset>
        <Text as="div" size="2" weight="medium" truncate data-testid="thumb-name">
          {item.relPath}
        </Text>
        <Flex justify="between" minHeight="var(--line-height-1)">
          <Text size="1" color="gray" data-testid="thumb-dims">
            {ready && (item.dims ? `${item.dims.width}×${item.dims.height}` : "—")}
          </Text>
          <Text size="1" color="gray">
            {ready && formatBytes(item.size)}
          </Text>
        </Flex>
      </button>
    </Card>
  );
}

export const ThumbGrid = () => (
  <View name="grid">
    {status.value && (
      <Text as="p" id="grid-status" color="gray" m="5">
        {status.value}
      </Text>
    )}
    <Grid id="thumb-grid" columns="repeat(auto-fill, minmax(230px, 1fr))" gap="3" p="3">
      {items.value.map((item, i) => (
        <ThumbCard key={`${i}:${item.relPath}`} item={item} onOpen={() => showImage(i)} />
      ))}
    </Grid>
  </View>
);
