import { useEffect, useState } from "preact/hooks";
import { decodeBitmap } from "/tiff.js";

export interface Decoded {
  bitmap: ImageBitmap | null;
  width: number;
  height: number;
  error: string;
}

const NONE: Decoded = { bitmap: null, width: 0, height: 0, error: "" };

/** `item`'s image decoded, and freed again once it is no longer needed. */
export function useBitmap(item: any): Decoded {
  const [decoded, setDecoded] = useState({ ...NONE, item: null });

  useEffect(() => {
    if (!item) return undefined;
    let live = true;
    let bitmap: ImageBitmap | undefined;
    decodeBitmap(item).then(
      (image) => {
        bitmap = image.bitmap;
        if (live) setDecoded({ ...image, item, error: "" });
        else bitmap.close();
      },
      (err) => live && setDecoded({ ...NONE, item, error: err.message }),
    );
    return () => {
      live = false;
      bitmap?.close();
      setDecoded({ ...NONE, item: null });
    };
  }, [item]);

  return decoded.item === item ? decoded : NONE;
}
