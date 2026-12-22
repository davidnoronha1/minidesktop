// Pure ES module replicating swaybg's exact rendering math (swaywm/swaybg
// background-image.c `render_background_image` + main.c `get_buffer_size`)
// plus POSIX shell and KDL string quoting.

export const MODES = [
  { id: "fill", label: "Fill", desc: "crop to cover" },
  { id: "fit", label: "Fit", desc: "letterbox" },
  { id: "stretch", label: "Stretch", desc: "ignore aspect" },
  { id: "center", label: "Center", desc: "no scaling" },
  { id: "tile", label: "Tile", desc: "repeat from top-left" },
  { id: "solid_color", label: "Solid color", desc: "background only" },
];

/**
 * Exact translation of swaybg's `render_background_image()` in background-image.c.
 * Returns placement in output buffer pixel coordinates [0..bufferW, 0..bufferH].
 */
export function computePlacement(mode, imageW, imageH, bufferW, bufferH) {
  const width = imageW;
  const height = imageH;
  const bw = bufferW;
  const bh = bufferH;

  if (mode === "solid_color" || width <= 0 || height <= 0 || bw <= 0 || bh <= 0) {
    return {
      dx: 0,
      dy: 0,
      dw: 0,
      dh: 0,
      scaleX: 1,
      scaleY: 1,
      originX: 0,
      originY: 0,
      repeat: false,
      drawImage: false,
    };
  }

  switch (mode) {
    case "stretch": {
      const scaleX = bw / width;
      const scaleY = bh / height;
      return {
        dx: 0,
        dy: 0,
        dw: width * scaleX,
        dh: height * scaleY,
        scaleX,
        scaleY,
        originX: 0,
        originY: 0,
        repeat: false,
        drawImage: true,
      };
    }
    case "fill": {
      const windowRatio = bw / bh;
      const bgRatio = width / height;
      if (windowRatio > bgRatio) {
        const scale = bw / width;
        const originY = bh / 2 / scale - height / 2;
        return {
          dx: 0,
          dy: originY * scale,
          dw: width * scale,
          dh: height * scale,
          scaleX: scale,
          scaleY: scale,
          originX: 0,
          originY,
          repeat: false,
          drawImage: true,
        };
      } else {
        const scale = bh / height;
        const originX = bw / 2 / scale - width / 2;
        return {
          dx: originX * scale,
          dy: 0,
          dw: width * scale,
          dh: height * scale,
          scaleX: scale,
          scaleY: scale,
          originX,
          originY: 0,
          repeat: false,
          drawImage: true,
        };
      }
    }
    case "fit": {
      const windowRatio = bw / bh;
      const bgRatio = width / height;
      if (windowRatio > bgRatio) {
        const scale = bh / height;
        const originX = bw / 2 / scale - width / 2;
        return {
          dx: originX * scale,
          dy: 0,
          dw: width * scale,
          dh: height * scale,
          scaleX: scale,
          scaleY: scale,
          originX,
          originY: 0,
          repeat: false,
          drawImage: true,
        };
      } else {
        const scale = bw / width;
        const originY = bh / 2 / scale - height / 2;
        return {
          dx: 0,
          dy: originY * scale,
          dw: width * scale,
          dh: height * scale,
          scaleX: scale,
          scaleY: scale,
          originX: 0,
          originY,
          repeat: false,
          drawImage: true,
        };
      }
    }
    case "center": {
      const originX = bw / 2 - width / 2;
      const originY = bh / 2 - height / 2;
      return {
        dx: originX,
        dy: originY,
        dw: width,
        dh: height,
        scaleX: 1,
        scaleY: 1,
        originX,
        originY,
        repeat: false,
        drawImage: true,
      };
    }
    case "tile": {
      return {
        dx: 0,
        dy: 0,
        dw: width,
        dh: height,
        scaleX: 1,
        scaleY: 1,
        originX: 0,
        originY: 0,
        repeat: true,
        drawImage: true,
      };
    }
    default:
      throw new Error(`Unsupported mode: ${mode}`);
  }
}

/**
 * POSIX single-quote escaping: wraps in `'...'`, replacing `'` with `'\''`.
 */
export function shellQuote(s) {
  return "'" + String(s).replace(/'/g, "'\\''") + "'";
}

/**
 * KDL v2 double-quoted string escaping. Unicode passes through verbatim.
 */
export function kdlQuote(s) {
  let out = '"';
  const str = String(s);
  for (let i = 0; i < str.length; i++) {
    const ch = str[i];
    const code = str.charCodeAt(i);
    if (ch === "\\") out += "\\\\";
    else if (ch === '"') out += '\\"';
    else if (ch === "\n") out += "\\n";
    else if (ch === "\r") out += "\\r";
    else if (ch === "\t") out += "\\t";
    else if (code === 0x08) out += "\\b";
    else if (code === 0x0c) out += "\\f";
    else if (code < 0x20 || code === 0x7f) out += `\\u{${code.toString(16)}}`;
    else out += ch;
  }
  return out + '"';
}

export function normalizeHexColor(val) {
  const s = String(val || "").trim().toLowerCase();
  if (/^#[0-9a-f]{6}$/.test(s)) return s;
  if (/^[0-9a-f]{6}$/.test(s)) return "#" + s;
  return "#1e1e2e";
}
