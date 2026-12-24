// One image large: zoom and pan, full screen, and cropping it to the screen.

import { useLayoutEffect, useRef } from "preact/hooks";
import { formatBytes } from "/imageinfo.js";
import { screenResolution } from "/screen.js";
import { isTiff } from "/tiff.js";
import { openFiles } from "../../../image-viewer/src/open";
import { item as shownItem, show, step, toolsOpen, view } from "../../../image-viewer/src/state";
import { cropLabel, saveCrop } from "../../../image-viewer/src/components/crop";
import { TiffImage } from "./TiffImage";
import { useImage } from "../../../image-viewer/src/components/useImage";
import { useKeys } from "../../../image-viewer/src/components/useKeys";
import { useZoomPan } from "../../../image-viewer/src/components/useZoomPan";
import { View } from "./View";
import { ViewerBar } from "./ViewerBar";
import styles from "./ViewerView.module.css";

export function ViewerView() {
  const item = shownItem.value;
  const stage = useRef<HTMLDivElement>(null);
  const { image, error, setError } = useImage(item);
  const zoom = useZoomPan(stage, image);

  useLayoutEffect(() => zoom.setCrop(null), [item]);

  useLayoutEffect(() => {
    if (!toolsOpen.value && zoom.cropping) zoom.setCrop(null);
  }, [toolsOpen.value]);

  const toggleCrop = () => {
    toolsOpen.value = true;
    const { w, h } = screenResolution();
    zoom.setCrop(zoom.cropping ? null : w / h);
  };
  const toggleFullscreen = () => {
    if (document.fullscreenElement) document.exitFullscreen();
    else stage.current?.requestFullscreen();
  };
  const save = async () => {
    try {
      openFiles([await saveCrop(item, zoom.cropRegion!)], "wallpaper");
    } catch (err: any) {
      if (err.name !== "AbortError") setError(`Could not save the crop: ${err.message}`);
    }
  };

  useKeys(view.value === "viewer", {
    Escape: zoom.cropping ? toggleCrop : () => show("grid"),
    ArrowLeft: () => step(-1),
    ArrowRight: () => step(1),
    f: zoom.fit,
    F: toggleFullscreen,
    c: toggleCrop,
    w: () => show("wallpaper"),
    1: zoom.actual,
    "+": zoom.zoomIn,
    "=": zoom.zoomIn,
    "-": zoom.zoomOut,
  });

  let info = "";
  if (zoom.cropRegion) info = cropLabel(zoom.cropRegion);
  else if (image.w) info = `${image.w}×${image.h} · ${formatBytes(item?.size)}`;

  return (
    <View name="viewer">
      <div hidden={!toolsOpen.value}>
        <ViewerBar zoom={zoom} info={info} onFullscreen={toggleFullscreen} onCrop={toggleCrop} onSaveCrop={save} />
      </div>
      <div
        id="viewer-stage"
        ref={stage}
        className={styles.stage}
        style={{ cursor: zoom.panning ? "grabbing" : zoom.pannable ? "grab" : undefined }}
        {...zoom.handlers}
      >
        <img
          id="viewer-img"
          className={styles.image}
          alt=""
          draggable={false}
          src={image.src || undefined}
          hidden={!image.src}
          style={zoom.imageStyle}
        />
        {item && image.item === item && isTiff(item.name) && (
          <TiffImage
            key={item.relPath}
            item={item}
            natural={image}
            view={zoom.view}
            stage={zoom.stage}
            onError={(err: any) => setError(`Cannot display ${item.name}: ${err.message}`)}
          />
        )}
        <div id="viewer-frame" className={styles.cropFrame} hidden={!zoom.frameStyle} style={zoom.frameStyle ?? {}} />
        <div
          id="viewer-selection"
          className={styles.selection}
          hidden={!zoom.selectionStyle}
          style={zoom.selectionStyle ?? {}}
        />
        <div id="viewer-error" className={styles.error} hidden={!error}>
          {error}
        </div>
      </div>
    </View>
  );
}
