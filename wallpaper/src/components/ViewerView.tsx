// One image large: zoom and pan, full screen, and cropping a part of it into a wallpaper.

import { Button, cx, useEvent } from "@aerogel/ui";
import { writeFile } from "@aerogel/ui/storage";
import { useLayoutEffect, useRef, useState } from "preact/hooks";
import { formatBytes } from "/imageinfo.js";
import { screenResolution } from "/screen.js";
import { decodeBitmap, isTiff, tiffDraw, tiffInfo } from "/tiff.js";
import { TiffImage } from "./TiffImage";
import { useZoomPan } from "./useZoomPan";
import { View, ViewBar } from "./View";
import styles from "./ViewerView.module.css";

const NONE = { w: 0, h: 0, size: 0, src: "", item: null as any };

function useImage(item: any) {
  const [image, setImage] = useState(NONE);
  const [error, setError] = useState("");

  useLayoutEffect(() => {
    setImage(NONE);
    setError("");
    if (!item) return undefined;
    let url = "";
    let live = true;
    (async () => {
      try {
        const blob = await item.getFile();
        if (!live) return;
        if (isTiff(item.name)) {
          const { width, height } = await tiffInfo(item);
          if (!live) return;
          item.dims = { width, height };
          item.size = blob.size;
          setImage({ w: width, h: height, size: blob.size, src: "", item });
          return;
        }
        url = URL.createObjectURL(blob);
        const probe = new Image();
        probe.src = url;
        await probe.decode().catch(() => {
          throw new Error("the browser cannot decode this file");
        });
        if (!live) return;
        item.dims = { width: probe.naturalWidth, height: probe.naturalHeight };
        item.size = blob.size;
        setImage({ w: probe.naturalWidth, h: probe.naturalHeight, size: blob.size, src: url, item: null });
      } catch (err: any) {
        if (live) setError(`Cannot display ${item.name}: ${err.message || err}`);
      }
    })();
    return () => {
      live = false;
      if (url) URL.revokeObjectURL(url);
    };
  }, [item]);

  return { image, error, setError };
}

async function saveRegion(item: any, rect: any) {
  const { w, h } = screenResolution();
  const handle = await (window as any).showSaveFilePicker({
    suggestedName: `${item.name.replace(/\.[^.]*$/, "")}-crop-${w}x${h}.png`,
    startIn: "pictures",
    types: [{ description: "PNG image", accept: { "image/png": [".png"] } }],
  });
  const canvas = new OffscreenCanvas(w, h);
  if (isTiff(item.name)) {
    await tiffDraw(item, { x: rect.sx, y: rect.sy, w: rect.sw, h: rect.sh }, canvas);
  } else {
    const { bitmap } = await decodeBitmap(item);
    const ctx = canvas.getContext("2d")!;
    ctx.imageSmoothingQuality = "high";
    ctx.drawImage(bitmap, rect.sx, rect.sy, rect.sw, rect.sh, 0, 0, w, h);
    bitmap.close();
  }
  await writeFile(handle, await canvas.convertToBlob({ type: "image/png" }));
  return handle;
}

function cropLabel({ sw }: any) {
  const up = screenResolution().w / sw;
  return `keeps ${Math.round(sw)}×${Math.round(screenResolution().h * (sw / screenResolution().w))} px${up > 1.01 ? `, ${up.toFixed(1)}× upscale` : ""}`;
}

export function ViewerView({ active, item, hasPrev, hasNext, onPrev, onNext, onBack, onLayouts, onCropSaved }: any) {
  const stage = useRef<HTMLDivElement>(null);
  const { image, error, setError } = useImage(item);
  const zoom = useZoomPan(stage, image);

  useLayoutEffect(() => zoom.setCrop(null), [item]);

  const toggleCrop = () => {
    const { w, h } = screenResolution();
    zoom.setCrop(zoom.cropping ? null : w / h);
  };
  const toggleFullscreen = () => {
    if (document.fullscreenElement) document.exitFullscreen();
    else stage.current?.requestFullscreen();
  };
  const saveCrop = async () => {
    try {
      await onCropSaved(await saveRegion(item, zoom.cropRect));
    } catch (err: any) {
      if (err.name !== "AbortError") setError(`Could not save the crop: ${err.message || err}`);
    }
  };

  useEvent(window, "keydown", (e: KeyboardEvent) => {
    if (
      !active ||
      e.ctrlKey ||
      e.metaKey ||
      e.altKey ||
      ["INPUT", "SELECT", "TEXTAREA"].includes((e.target as HTMLElement)?.tagName)
    )
      return;
    const keys: Record<string, () => void> = {
      Escape: zoom.cropping ? toggleCrop : onBack,
      ArrowLeft: onPrev,
      ArrowRight: onNext,
      f: zoom.fit,
      F: toggleFullscreen,
      c: toggleCrop,
      w: onLayouts,
      1: zoom.actual,
      "+": () => zoom.zoomBy(1.25),
      "=": () => zoom.zoomBy(1.25),
      "-": () => zoom.zoomBy(1 / 1.25),
    };
    keys[e.key]?.();
  });

  let info = "";
  if (zoom.cropRect) info = cropLabel(zoom.cropRect);
  else if (image.w) info = `${image.w}×${image.h} · ${formatBytes(image.size)}`;

  return (
    <View id="view-viewer" active={active}>
      <ViewBar>
        <Button id="btn-to-grid" variant="ghost" title="Library (Esc)" onClick={onBack}>
          ← Library
        </Button>
        <Button id="btn-prev" variant="icon" title="Previous (←)" disabled={!hasPrev} onClick={onPrev}>
          ‹
        </Button>
        <Button id="btn-next" variant="icon" title="Next (→)" disabled={!hasNext} onClick={onNext}>
          ›
        </Button>
        <span class={styles.separator} />
        <Button id="btn-fit" title="Fit to window (f)" onClick={zoom.fit}>
          Fit
        </Button>
        <Button id="btn-actual" title="100% (1)" onClick={zoom.actual}>
          100%
        </Button>
        <Button id="btn-zoom-out" variant="icon" title="Zoom out (−)" onClick={() => zoom.zoomBy(1 / 1.25)}>
          −
        </Button>
        <Button id="btn-zoom-in" variant="icon" title="Zoom in (+)" onClick={() => zoom.zoomBy(1.25)}>
          +
        </Button>
        <label class={styles.zoom} title="Zoom (%)">
          <input
            id="zoom-input"
            type="number"
            min="2"
            max="3200"
            step="10"
            aria-label="Zoom percent"
            value={zoom.percent}
            // preact/compat turns onChange of a text or number input into onInput; the capture form it leaves alone.
            onChangeCapture={(e) => zoom.setPercent(Number(e.currentTarget.value))}
          />
          %
        </label>
        <Button id="btn-fullscreen" title="Full screen (Shift+F)" onClick={toggleFullscreen}>
          Full screen
        </Button>
        <span class={styles.separator} />
        <Button
          id="btn-crop"
          title="Frame part of the image for this screen (c)"
          aria-pressed={zoom.cropping}
          onClick={toggleCrop}
        >
          {zoom.cropping ? "Cancel crop" : "Crop to screen"}
        </Button>
        <Button id="btn-save-crop" variant="primary" hidden={!zoom.cropping} onClick={saveCrop}>
          Use as wallpaper…
        </Button>
        <Button id="btn-to-wallpaper" variant="primary" title="Wallpaper layouts (w)" onClick={onLayouts}>
          Wallpaper layouts
        </Button>
        <span id="viewer-info" class={styles.info}>
          {info}
        </span>
      </ViewBar>
      <div id="viewer-stage" ref={stage} class={cx(styles.stage, zoom.pannable && styles.pannable, zoom.panning && styles.panning)} {...zoom.handlers}>
        <img
          id="viewer-img"
          class={styles.image}
          alt=""
          draggable={false}
          src={image.src || undefined}
          hidden={!image.src}
          style={zoom.imageStyle}
        />
        {image.item === item && item && isTiff(item.name) && (
          <TiffImage
            key={item.relPath}
            item={item}
            natural={image}
            view={zoom.view}
            stage={zoom.stage}
            onError={(err: any) => setError(`Cannot display ${item.name}: ${err.message}`)}
          />
        )}
        <div id="viewer-frame" class={styles.cropFrame} hidden={!zoom.frameStyle} style={zoom.frameStyle || {}} />
        <div
          id="viewer-selection"
          class={styles.selection}
          hidden={!zoom.selectionStyle}
          style={zoom.selectionStyle || {}}
        />
        <div id="viewer-error" class={styles.error} hidden={!error}>
          {error}
        </div>
      </div>
    </View>
  );
}
