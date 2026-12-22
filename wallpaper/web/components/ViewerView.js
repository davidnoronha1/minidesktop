// One image large: zoom and pan, full screen, and cropping a part of it into a wallpaper.

import { Button, html, useEvent, useLayoutEffect, useRef, useState } from "../ui/index.js";
import { formatBytes } from "../imageinfo.js";
import { screenResolution } from "../screen.js";
import { isTiff, tiffDraw, tiffInfo } from "../tiff.js";
import { TiffImage } from "./TiffImage.js";
import { useZoomPan } from "./useZoomPan.js";

const NONE = { w: 0, h: 0, size: 0, src: "" };

/** The natural size of `item` and, unless it is a TIFF, its object URL once loaded. */
function useImage(item) {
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
          item.dims = { width, height, format: item.format };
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
        item.dims = { width: probe.naturalWidth, height: probe.naturalHeight, format: item.format };
        item.size = blob.size;
        setImage({ w: probe.naturalWidth, h: probe.naturalHeight, size: blob.size, src: url });
      } catch (err) {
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

/** Saves the framed region at screen size as a new PNG and returns its file handle. */
async function saveRegion(item, rect) {
  const { w, h } = screenResolution();
  // The picker comes first: it needs the click that is still fresh.
  const handle = await window.showSaveFilePicker({
    suggestedName: `${item.name.replace(/\.[^.]*$/, "")}-crop-${w}x${h}.png`,
    startIn: "pictures",
    types: [{ description: "PNG image", accept: { "image/png": [".png"] } }],
  });
  const canvas = new OffscreenCanvas(w, h);
  const ctx = canvas.getContext("2d");
  if (isTiff(item.name)) {
    // Only the framed region is decoded, at full quality.
    await tiffDraw(item, { x: rect.sx, y: rect.sy, w: rect.sw, h: rect.sh }, canvas);
  } else {
    const bitmap = await createImageBitmap(await item.getFile(), { imageOrientation: "from-image" });
    ctx.imageSmoothingQuality = "high";
    ctx.drawImage(bitmap, rect.sx, rect.sy, rect.sw, rect.sh, 0, 0, w, h);
    bitmap.close();
  }
  const writable = await handle.createWritable();
  await writable.write(await canvas.convertToBlob({ type: "image/png" }));
  await writable.close();
  return handle;
}

/** What a crop keeps, and how much it has to be enlarged to fill the screen. */
function cropLabel({ sw, sh }) {
  const up = screenResolution().w / sw;
  return `keeps ${Math.round(sw)}×${Math.round(sh)} px${up > 1.01 ? `, ${up.toFixed(1)}× upscale` : ""}`;
}

export function ViewerView({ active, item, hasPrev, hasNext, onPrev, onNext, onBack, onLayouts, onCropSaved }) {
  const stage = useRef(null);
  const { image, error, setError } = useImage(item);
  const zoom = useZoomPan(stage, image);

  // A new image starts fitted and uncropped.
  useLayoutEffect(() => zoom.setCrop(null), [item]);

  const toggleCrop = () => {
    const { w, h } = screenResolution();
    zoom.setCrop(zoom.cropping ? null : w / h);
  };
  const toggleFullscreen = () => {
    if (document.fullscreenElement) document.exitFullscreen();
    else stage.current.requestFullscreen();
  };
  const saveCrop = async () => {
    try {
      await onCropSaved(await saveRegion(item, zoom.cropRect));
    } catch (err) {
      if (err.name !== "AbortError") setError(`Could not save the crop: ${err.message || err}`);
    }
  };

  useEvent(window, "keydown", (e) => {
    if (!active || e.ctrlKey || e.metaKey || e.altKey || ["INPUT", "SELECT", "TEXTAREA"].includes(e.target?.tagName)) return;
    const keys = {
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

  return html`<main id="view-viewer" class="view" hidden=${!active}>
    <div class="viewer-bar">
      <${Button} id="btn-to-grid" variant="ghost" title="Library (Esc)" onClick=${onBack}>← Library<//>
      <${Button} id="btn-prev" variant="icon" title="Previous (←)" disabled=${!hasPrev} onClick=${onPrev}>‹<//>
      <${Button} id="btn-next" variant="icon" title="Next (→)" disabled=${!hasNext} onClick=${onNext}>›<//>
      <span class="bar-sep"></span>
      <${Button} id="btn-fit" title="Fit to window (f)" onClick=${zoom.fit}>Fit<//>
      <${Button} id="btn-actual" title="100% (1)" onClick=${zoom.actual}>100%<//>
      <${Button} id="btn-zoom-out" variant="icon" title="Zoom out (−)" onClick=${() => zoom.zoomBy(1 / 1.25)}>−<//>
      <${Button} id="btn-zoom-in" variant="icon" title="Zoom in (+)" onClick=${() => zoom.zoomBy(1.25)}>+<//>
      <label class="zoom-field" title="Zoom (%)">
        <input id="zoom-input" type="number" min="2" max="3200" step="10" aria-label="Zoom percent" value=${zoom.percent}
          onChange=${(e) => zoom.setPercent(Number(e.target.value))} />%
      </label>
      <${Button} id="btn-fullscreen" title="Full screen (Shift+F)" onClick=${toggleFullscreen}>Full screen<//>
      <span class="bar-sep"></span>
      <${Button} id="btn-crop" title="Frame part of the image for this screen (c)" aria-pressed=${zoom.cropping} onClick=${toggleCrop}>
        ${zoom.cropping ? "Cancel crop" : "Crop to screen"}
      <//>
      <${Button} id="btn-save-crop" variant="primary" hidden=${!zoom.cropping} onClick=${saveCrop}>Use as wallpaper…<//>
      <${Button} id="btn-to-wallpaper" variant="primary" title="Wallpaper layouts (w)" onClick=${onLayouts}>Wallpaper layouts<//>
      <span id="viewer-info" class="viewer-info">${info}</span>
    </div>
    <div id="viewer-stage" ref=${stage} class=${zoom.stageClass} ...${zoom.handlers}>
      <img id="viewer-img" alt="" draggable=${false} src=${image.src || undefined} hidden=${!image.src} style=${zoom.imageStyle} />
      ${image.item === item && item && isTiff(item.name) && html`<${TiffImage} key=${item.relPath} item=${item} natural=${image}
        view=${zoom.view} stage=${zoom.stage} onError=${(err) => setError(`Cannot display ${item.name}: ${err.message}`)} />`}
      <div id="viewer-frame" class="crop-frame" hidden=${!zoom.frameStyle} style=${zoom.frameStyle || {}}></div>
      <div id="viewer-selection" class="zoom-selection" hidden=${!zoom.selectionStyle} style=${zoom.selectionStyle || {}}></div>
      <div id="viewer-error" class="status-msg" hidden=${!error}>${error}</div>
    </div>
  </main>`;
}
