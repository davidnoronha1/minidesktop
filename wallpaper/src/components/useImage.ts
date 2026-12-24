import { useLayoutEffect, useState } from "preact/hooks";
import { isTiff, tiffInfo } from "/tiff.js";

const NONE = { w: 0, h: 0, src: "", item: null as any };

/** The size of `item`'s image and, unless it is a TIFF, a URL to show it from. */
export function useImage(item: any) {
  const [image, setImage] = useState(NONE);
  const [error, setError] = useState("");

  useLayoutEffect(() => {
    setImage(NONE);
    setError("");
    if (!item) return undefined;
    let src = "";
    let live = true;

    async function load() {
      const file = await item.getFile();
      if (!live) return;
      item.size = file.size;
      if (isTiff(item.name)) {
        item.dims = await tiffInfo(item);
      } else {
        src = URL.createObjectURL(file);
        const probe = new Image();
        probe.src = src;
        await probe.decode().catch(() => {
          throw new Error("the browser cannot decode this file");
        });
        item.dims = { width: probe.naturalWidth, height: probe.naturalHeight };
      }
      if (live) setImage({ w: item.dims.width, h: item.dims.height, src, item });
    }
    load().catch((err) => live && setError(`Cannot display ${item.name}: ${err.message}`));
    return () => {
      live = false;
      if (src) URL.revokeObjectURL(src);
    };
  }, [item]);

  return { image, error, setError };
}
