// Reads image dimensions from the file header without decoding the pixels, so
// the grid can show sizes for thousands of files cheaply.

const HEAD_BYTES = 1 << 20; // JPEG size markers can sit behind a large EXIF block

export const IMAGE_EXTENSIONS = ["png", "jpg", "jpeg", "gif", "webp", "bmp", "avif", "svg", "tif", "tiff"];

export function extensionOf(name) {
  const m = /\.([^./\\]+)$/.exec(name || "");
  return m ? m[1].toLowerCase() : "";
}

export function isImageName(name) {
  return IMAGE_EXTENSIONS.includes(extensionOf(name));
}

/** Human-readable byte count (1536 -> "1.5 KB"). */
export function formatBytes(bytes) {
  if (!Number.isFinite(bytes) || bytes <= 0) return "";
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}

/** Returns { format, width, height } from the header, or null if unknown. */
export async function probeImage(blob) {
  const head = new Uint8Array(await blob.slice(0, HEAD_BYTES).arrayBuffer());
  return parseHeader(head);
}

export function parseHeader(b) {
  const u16le = (i) => b[i] | (b[i + 1] << 8);
  const u24le = (i) => b[i] | (b[i + 1] << 8) | (b[i + 2] << 16);
  const u16be = (i) => (b[i] << 8) | b[i + 1];
  const u32be = (i) => ((b[i] << 24) | (b[i + 1] << 16) | (b[i + 2] << 8) | b[i + 3]) >>> 0;
  const i32le = (i) => b[i] | (b[i + 1] << 8) | (b[i + 2] << 16) | (b[i + 3] << 24);
  const ascii = (i, n) => String.fromCharCode(...b.subarray(i, i + n));

  if (b.length >= 24 && b[0] === 0x89 && ascii(1, 3) === "PNG") {
    return { format: "png", width: u32be(16), height: u32be(20) };
  }
  if (b.length >= 10 && ascii(0, 3) === "GIF") {
    return { format: "gif", width: u16le(6), height: u16le(8) };
  }
  if (b.length >= 26 && ascii(0, 2) === "BM") {
    return { format: "bmp", width: i32le(18), height: Math.abs(i32le(22)) };
  }
  if (b.length >= 26 && ascii(0, 4) === "RIFF" && ascii(8, 4) === "WEBP") {
    const kind = ascii(12, 4);
    if (kind === "VP8 " && b.length >= 30) {
      return { format: "webp", width: u16le(26) & 0x3fff, height: u16le(28) & 0x3fff };
    }
    if (kind === "VP8L") {
      const v = (b[21] | (b[22] << 8) | (b[23] << 16) | (b[24] << 24)) >>> 0;
      return { format: "webp", width: (v & 0x3fff) + 1, height: ((v >>> 14) & 0x3fff) + 1 };
    }
    if (kind === "VP8X" && b.length >= 30) {
      return { format: "webp", width: 1 + u24le(24), height: 1 + u24le(27) };
    }
    return null;
  }
  if (b.length >= 4 && b[0] === 0xff && b[1] === 0xd8) {
    let i = 2;
    while (i + 9 < b.length) {
      if (b[i] !== 0xff) {
        i++;
        continue;
      }
      const marker = b[i + 1];
      if (marker === 0xff) {
        i++;
        continue;
      }
      // Start-of-frame markers, excluding DHT (c4), JPG (c8) and DAC (cc).
      if (marker >= 0xc0 && marker <= 0xcf && marker !== 0xc4 && marker !== 0xc8 && marker !== 0xcc) {
        return { format: "jpeg", width: u16be(i + 7), height: u16be(i + 5) };
      }
      if (marker === 0xd8 || marker === 0x01 || (marker >= 0xd0 && marker <= 0xd7)) {
        i += 2;
        continue;
      }
      i += 2 + u16be(i + 2);
    }
  }
  return null;
}
