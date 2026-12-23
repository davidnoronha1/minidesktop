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
 * Translation of swaybg's `render_background_image()` in background-image.c.
 * Returns placement in output buffer pixel coordinates [0..bufferW, 0..bufferH].
 */
export function computePlacement(mode, width, height, bw, bh) {
  const place = (dx, dy, dw, dh, repeat = false) => ({ dx, dy, dw, dh, repeat, drawImage: true });

  if (mode === "solid_color" || width <= 0 || height <= 0 || bw <= 0 || bh <= 0) {
    return { dx: 0, dy: 0, dw: 0, dh: 0, repeat: false, drawImage: false };
  }

  switch (mode) {
    case "stretch":
      return place(0, 0, width * (bw / width), height * (bh / height));
    case "fill":
    case "fit": {
      // Scaled to the output's width (and centred vertically), or to its height.
      const byWidth = (mode === "fill") === (bw / bh > width / height);
      const scale = byWidth ? bw / width : bh / height;
      const dx = byWidth ? 0 : (bw / 2 / scale - width / 2) * scale;
      const dy = byWidth ? (bh / 2 / scale - height / 2) * scale : 0;
      return place(dx, dy, width * scale, height * scale);
    }
    case "center":
      return place(bw / 2 - width / 2, bh / 2 - height / 2, width, height);
    case "tile":
      return place(0, 0, width, height, true);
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
