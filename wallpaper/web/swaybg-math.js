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
 * Mirrors swaybg's `get_buffer_size` with wp_fractional_scale_v1
 * (FRACT_DENOM = 120, round half up).
 */
export function getBufferSize(logicalW, logicalH, scale) {
  const s = Number.isFinite(scale) && scale > 0 ? scale : 1.0;
  const prefFract = Math.round(s * 120) || 120;
  return {
    width: Math.floor((logicalW * prefFract + 60) / 120),
    height: Math.floor((logicalH * prefFract + 60) / 120),
  };
}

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
 * Draws `bitmap` (at its real pixel dimensions `imageW x imageH`) onto `canvas`
 * representing an output buffer of `bufferW x bufferH`, matching swaybg's Cairo
 * rendering exactly (background color painted first, then clipped render).
 */
export function renderPreview(canvas, bitmap, imageW, imageH, mode, bufferW, bufferH, bgColor) {
  const ctx = canvas.getContext("2d");
  if (!ctx) return;
  const cw = canvas.width;
  const ch = canvas.height;

  ctx.save();
  ctx.setTransform(1, 0, 0, 1, 0, 0);
  ctx.fillStyle = bgColor || "#000000";
  ctx.fillRect(0, 0, cw, ch);

  if (mode === "solid_color" || !bitmap || imageW <= 0 || imageH <= 0 || bufferW <= 0 || bufferH <= 0) {
    ctx.restore();
    return;
  }

  ctx.beginPath();
  ctx.rect(0, 0, cw, ch);
  ctx.clip();

  // Map swaybg buffer pixels [0..bufferW, 0..bufferH] to canvas pixels [0..cw, 0..ch].
  const sx = cw / bufferW;
  const sy = ch / bufferH;
  ctx.imageSmoothingEnabled = true;
  ctx.imageSmoothingQuality = "high";

  const p = computePlacement(mode, imageW, imageH, bufferW, bufferH);
  if (!p.drawImage) {
    ctx.restore();
    return;
  }

  if (p.repeat) {
    // Tile in buffer pixel coordinates starting at (0, 0) with exact (imageW, imageH) period.
    const tileW = imageW * sx;
    const tileH = imageH * sy;
    if (tileW < 0.5 || tileH < 0.5) {
      // Avoid pathological loops for 1px images on tiny preview canvases.
      ctx.restore();
      return;
    }
    const cols = Math.ceil(bufferW / imageW);
    const rows = Math.ceil(bufferH / imageH);
    // Clip very large repeat counts visually by using a scaled pattern when possible.
    if (cols * rows > 1600) {
      const tmp = document.createElement("canvas");
      tmp.width = Math.max(1, Math.round(tileW));
      tmp.height = Math.max(1, Math.round(tileH));
      tmp.getContext("2d").drawImage(bitmap, 0, 0, tmp.width, tmp.height);
      const pat = ctx.createPattern(tmp, "repeat");
      if (pat) {
        ctx.fillStyle = pat;
        ctx.fillRect(0, 0, cw, ch);
      }
    } else {
      for (let r = 0; r < rows; r++) {
        for (let c = 0; c < cols; c++) {
          ctx.drawImage(bitmap, c * imageW * sx, r * imageH * sy, imageW * sx, imageH * sy);
        }
      }
    }
  } else {
    ctx.drawImage(bitmap, p.dx * sx, p.dy * sy, p.dw * sx, p.dh * sy);
  }
  ctx.restore();
}

/**
 * POSIX single-quote escaping: wraps in `'...'`, replacing `'` with `'\''`.
 */
export function shellQuote(s) {
  return "'" + String(s).replace(/'/g, "'\\''") + "'";
}

function isSimpleToken(s) {
  return /^[A-Za-z0-9._:-]+$/.test(s);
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

export function formatShellCommand({ outputName, imagePath, mode, color }) {
  const c = normalizeHexColor(color);
  const parts = ["swaybg"];
  if (outputName) {
    parts.push("-o", isSimpleToken(outputName) ? outputName : shellQuote(outputName));
  }
  if (mode !== "solid_color" && imagePath) {
    parts.push("-i", shellQuote(imagePath), "-m", mode);
  }
  parts.push("-c", shellQuote(c));
  return parts.join(" ");
}

export function formatNiriLine({ outputName, imagePath, mode, color }) {
  const c = normalizeHexColor(color);
  const args = ["swaybg"];
  if (outputName) {
    args.push("-o", outputName);
  }
  if (mode !== "solid_color" && imagePath) {
    args.push("-i", imagePath, "-m", mode);
  }
  args.push("-c", c);
  return "spawn-at-startup " + args.map(kdlQuote).join(" ");
}
