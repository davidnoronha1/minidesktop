// Wallpaper backends and environments: per-backend mode mapping, the exact
// placement math each setter uses, the apply-now command, and the
// persistent-config snippet for each compositor/desktop.
//
// Placement is returned as draw ops in *output buffer pixels*, so the
// preview canvas can reproduce what the setter would paint:
//   { kind: "image", sx, sy, sw, sh, dx, dy, dw, dh }  (source rect -> dest rect)
//   { kind: "tile", ox, oy, tw, th }                   (repeat, anchored at ox,oy)
// plus `bg`, the colour of any area the image leaves uncovered. An output is taken to be at
// scale 1 at the screen's origin, so buffer pixels are also logical pixels.
//
// Sources (function names are in the upstream files named):
//   swaybg      swaywm/swaybg background-image.c render_background_image(),
//               main.c get_buffer_size()
//   sway        swaywm/sway sway/commands/output/background.c
//               output_cmd_background(), common/stringop.c expand_path()
//               (wordexp), split_args(), strip_quotes(), unescape_string(),
//               sway/config.c do_var_replacement(); sway/config/output.c
//               spawn_swaybg() passes the fallback colour as `-c`
//   feh         derf/feh src/wallpaper.c feh_wm_set_bg_filled(),
//               feh_wm_set_bg_maxed(), feh_wm_set_bg_scaled(),
//               feh_wm_set_bg_centered(); tile = root pixmap (X tiles it)
//   xwallpaper  stoeckmann/xwallpaper main.c transform(), tile();
//               outputs.c get_output() (no --output = whole X screen)
//   GNOME       GNOME/mutter src/compositor/meta-background.c
//               get_texture_area(), meta_background_get_texture()
//   hyprpaper   hyprwm/hyprpaper src/ui/UI.cpp (toFitMode, black m_bg);
//               hyprwm/hyprtoolkit src/renderer/gl/OpenGL.cpp
//               containImage(), coverImage(), tileImage()
//   swww        LGFae/swww client/src/imgproc.rs img_resize_crop(),
//               img_resize_fit(), img_resize_stretch(), img_pad();
//               client/src/cli.rs ResizeStrategy
//   Plasma      plasma-workspace wallpapers/image/plasma-apply-wallpaperimage.cpp
//               (fill-mode map, rejects paths containing ')

import { computePlacement as swaybgPlacement, kdlQuote, normalizeHexColor, shellQuote } from "./swaybg-math.js";

// --- Backends --------------------------------------------------------------

// `needs`: what the session must provide. "layer-shell" = a Wayland
// compositor with wlr-layer-shell (not GNOME). `color`: how the
// background colour is applied ("arg" = a command-line flag).
export const BACKENDS = [
  {
    id: "swaybg",
    label: "swaybg",
    needs: "layer-shell",
    perOutput: true,
    color: "arg",
    colorFlag: "-c",
    modes: { fill: "-m fill", fit: "-m fit", stretch: "-m stretch", center: "-m center", tile: "-m tile", solid_color: "-m solid_color" },
  },
  {
    id: "feh",
    label: "feh",
    needs: "x11",
    perOutput: false,
    color: "arg",
    colorFlag: "--image-bg",
    modes: { fill: "--bg-fill", fit: "--bg-max", stretch: "--bg-scale", center: "--bg-center", tile: "--bg-tile", solid_color: null },
  },
  {
    id: "xwallpaper",
    label: "xwallpaper",
    needs: "x11",
    perOutput: true,
    color: "black",
    modes: { fill: "--zoom", fit: "--maximize", stretch: "--stretch", center: "--center", tile: "--tile", solid_color: null },
  },
  {
    id: "gsettings",
    label: "GNOME (gsettings)",
    needs: "gnome",
    perOutput: false,
    color: "arg",
    colorFlag: "primary-color",
    modes: { fill: "zoom", fit: "scaled", stretch: "stretched", center: "centered", tile: "wallpaper", solid_color: "none" },
  },
  {
    id: "hyprpaper",
    label: "hyprpaper",
    needs: "layer-shell",
    perOutput: true,
    color: "black",
    modes: { fill: "cover", fit: "contain", stretch: "fill", center: null, tile: "tile", solid_color: null },
  },
  {
    id: "swww",
    label: "swww",
    needs: "layer-shell",
    perOutput: true,
    color: "arg",
    colorFlag: "--fill-color",
    modes: { fill: "--resize crop", fit: "--resize fit", stretch: "--resize stretch", center: "--resize no", tile: null, solid_color: "clear" },
  },
  {
    id: "plasma",
    label: "KDE Plasma",
    bin: "plasma-apply-wallpaperimage",
    needs: "kde",
    perOutput: false,
    color: "plasma",
    modes: { fill: "preserveAspectCrop", fit: "preserveAspectFit", stretch: "stretch", center: "pad", tile: null, solid_color: null },
  },
];

export function backendById(id) {
  return BACKENDS.find((b) => b.id === id) || BACKENDS[0];
}

// --- Environments (where the persistent snippet goes) ----------------------

export const ENVIRONMENTS = [
  { id: "niri", label: "niri", file: "~/.config/niri/config.kdl", session: "wayland" },
  { id: "sway-output", label: "sway (output bg)", file: "~/.config/sway/config", session: "wayland" },
  { id: "sway", label: "sway (exec)", file: "~/.config/sway/config", session: "wayland" },
  { id: "hyprland", label: "Hyprland", file: "~/.config/hypr/hyprland.conf", session: "wayland" },
  { id: "river", label: "river", file: "~/.config/river/init", session: "wayland" },
  { id: "labwc", label: "labwc", file: "~/.config/labwc/autostart", session: "wayland" },
  { id: "wayland", label: "Other Wayland", file: "your compositor's autostart", session: "wayland" },
  { id: "i3", label: "i3", file: "~/.config/i3/config", session: "x11" },
  { id: "x11", label: "X11 (~/.xprofile)", file: "~/.xprofile or ~/.xinitrc", session: "x11" },
  { id: "gnome", label: "GNOME", file: "", session: "any" },
  { id: "kde", label: "KDE Plasma", file: "", session: "any" },
];

export function envById(id) {
  return ENVIRONMENTS.find((e) => e.id === id) || ENVIRONMENTS.find((e) => e.id === "wayland");
}

/** Short reason a backend doesn't fit the environment, or "" if it does. */
export function backendIncompatibility(backendId, envId) {
  const { session } = envById(envId);
  switch (backendById(backendId).needs) {
    case "layer-shell":
      if (session === "wayland" || envId === "kde") return "";
      return envId === "gnome" ? "GNOME has no layer-shell" : "needs a Wayland layer-shell compositor";
    case "x11":
      return session === "x11" ? "" : "X11 only (on Wayland it would only paint the Xwayland root)";
    case "gnome":
      return envId === "gnome" ? "" : "GNOME only";
    case "kde":
      return envId === "kde" ? "" : "KDE Plasma only";
  }
}

// --- Placement math ---------------------------------------------------------

function imageOp(w, h, dx, dy, dw, dh) {
  return { kind: "image", sx: 0, sy: 0, sw: w, sh: h, dx, dy, dw, dh };
}

// swaybg's maths, which other setters share for some of their modes.
function fromSwaybg(mode, w, h, W, H) {
  const p = swaybgPlacement(mode, w, h, W, H);
  if (!p.drawImage) return [];
  if (p.repeat) return [{ kind: "tile", ox: 0, oy: 0, tw: w, th: h }];
  return [imageOp(w, h, p.dx, p.dy, p.dw, p.dh)];
}

// feh src/wallpaper.c: plain C ints, integer division and `>> 1`.
function fehOps(mode, w, h, W, H) {
  switch (mode) {
    case "fill": {
      // feh_wm_set_bg_filled(): crop a W:H window out of the image, scale it to W x H.
      const cutX = w * H > h * W;
      const rw = cutX ? Math.trunc((h * W) / H) : w;
      const rh = !cutX ? Math.trunc((w * H) / W) : h;
      const rx = cutX ? (w - rw) >> 1 : 0;
      const ry = !cutX ? (h - rh) >> 1 : 0;
      return [{ kind: "image", sx: rx, sy: ry, sw: rw, sh: rh, dx: 0, dy: 0, dw: W, dh: H }];
    }
    case "fit": {
      // feh_wm_set_bg_maxed()
      const borderX = !(w * H > h * W);
      const rw = borderX ? Math.trunc((w * H) / h) : W;
      const rh = !borderX ? Math.trunc((h * W) / w) : H;
      const mx = (W - rw) >> 1;
      const my = (H - rh) >> 1;
      return [imageOp(w, h, borderX ? mx : 0, !borderX ? my : 0, rw, rh)];
    }
    case "stretch":
      // feh_wm_set_bg_scaled()
      return [imageOp(w, h, 0, 0, W, H)];
    case "center":
      // feh_wm_set_bg_centered(): offset = (W - w) >> 1 (arithmetic shift).
      return [imageOp(w, h, (W - w) >> 1, (H - h) >> 1, w, h)];
    default:
      // --bg-tile sets the image itself as the root pixmap; X tiles it from the origin.
      return fromSwaybg(mode, w, h, W, H);
  }
}

// mutter meta-background.c get_texture_area(). For every style except
// "wallpaper" the texture is the image at 1:1; ints truncate.
function gnomeOps(mode, w, h, W, H) {
  const half = (v) => Math.trunc(v / 2);
  switch (mode) {
    case "stretch":
      return [imageOp(w, h, 0, 0, W, H)];
    case "center":
      return [imageOp(w, h, half(W) - half(w), half(H) - half(h), w, h)];
    case "fill":
    case "fit": {
      const xs = Math.fround(W / w);
      const ys = Math.fround(H / h);
      const horizontal = (mode === "fit" && xs < ys) || (mode === "fill" && xs > ys);
      if (horizontal) {
        const ih = Math.trunc(Math.fround(h * xs));
        return [imageOp(w, h, 0, half(H) - half(ih), W, ih)];
      }
      const iw = Math.trunc(Math.fround(w * ys));
      return [imageOp(w, h, half(W) - half(iw), 0, iw, H)];
    }
    default:
      // WALLPAPER ("tile"): one tile centred on the whole screen, repeated.
      return [{ kind: "tile", ox: half(W - w), oy: half(H - h), tw: w, th: h }];
  }
}

// swww imgproc.rs. crop: fast_image_resize fit_into_destination((0.5, 0.5))
// (float centred crop = cover). fit: f32 target size truncated to u32, then
// img_pad() centres with integer borders. no: img_pad() without resizing.
function swwwPad(w, h, W, H) {
  const axis = (img, dst) => (img > dst ? -Math.trunc((img - dst) / 2) : Math.trunc((dst - img) / 2));
  return [imageOp(w, h, axis(w, W), axis(h, H), w, h)];
}

function swwwOps(mode, w, h, W, H) {
  switch (mode) {
    case "center":
      return swwwPad(w, h, W, H);
    case "fit": {
      if (w === W && h === H) return [imageOp(w, h, 0, 0, W, H)];
      if (w === W || h === H) return swwwPad(w, h, W, H);
      const f = Math.fround;
      const ratio = f(W / H);
      const imgR = f(w / h);
      let tw;
      let th;
      if (ratio > imgR) {
        const scale = f(H / h);
        tw = Math.trunc(f(w * scale));
        th = H;
      } else {
        const scale = f(W / w);
        tw = W;
        th = Math.trunc(f(h * scale));
      }
      return [imageOp(w, h, Math.trunc((W - tw) / 2), Math.trunc((H - th) / 2), tw, th)];
    }
    default:
      return fromSwaybg(mode, w, h, W, H);
  }
}

// The setters whose maths differs from swaybg's in some mode. The rest draw what swaybg draws:
// xwallpaper's transform(), hyprtoolkit's cover/contain/tile and Plasma's Qt Quick fill modes.
const SETTER_OPS = { feh: fehOps, gsettings: gnomeOps, swww: swwwOps };

/**
 * Computes what `backend` paints on a W x H output for `mode`.
 * Returns { bg, ops } with ops in buffer pixels of the output.
 */
export function placement(backendId, mode, w, h, W, H, color) {
  const b = backendById(backendId);
  const bg = b.color === "black" ? "#000000" : normalizeHexColor(color);
  if (!b.modes[mode] || mode === "solid_color" || w <= 0 || h <= 0 || W <= 0 || H <= 0) {
    return { bg, ops: [] };
  }
  return { bg, ops: (SETTER_OPS[b.id] || fromSwaybg)(mode, w, h, W, H) };
}

/** Paints a placement onto a canvas that represents a W x H output buffer. */
export function renderOps(canvas, bitmap, pl, bufferW, bufferH, imageW) {
  const ctx = canvas.getContext("2d");
  if (!ctx) return;
  const cw = canvas.width;
  const ch = canvas.height;
  ctx.save();
  ctx.setTransform(1, 0, 0, 1, 0, 0);
  ctx.fillStyle = pl.bg || "#000000";
  ctx.fillRect(0, 0, cw, ch);
  if (!bitmap || !pl.ops.length || bufferW <= 0 || bufferH <= 0) {
    ctx.restore();
    return;
  }
  ctx.beginPath();
  ctx.rect(0, 0, cw, ch);
  ctx.clip();
  const sx = cw / bufferW;
  const sy = ch / bufferH;
  ctx.imageSmoothingEnabled = true;
  ctx.imageSmoothingQuality = "high";
  for (const op of pl.ops) {
    if (op.kind === "image") {
      // The bitmap may be a reduced decode of the image; op.s* are in the image's own pixels.
      const k = bitmap.width / imageW || 1;
      ctx.drawImage(bitmap, op.sx * k, op.sy * k, op.sw * k, op.sh * k, op.dx * sx, op.dy * sy, op.dw * sx, op.dh * sy);
      continue;
    }
    const tw = op.tw * sx;
    const th = op.th * sy;
    if (tw < 0.5 || th < 0.5) continue;
    // First tile at or left/above the canvas origin, keeping the phase.
    const x0 = op.ox - Math.ceil(op.ox / op.tw) * op.tw;
    const y0 = op.oy - Math.ceil(op.oy / op.th) * op.th;
    const cols = Math.ceil((bufferW - x0) / op.tw);
    const rows = Math.ceil((bufferH - y0) / op.th);
    if (cols * rows > 1600) {
      const tmp = document.createElement("canvas");
      tmp.width = Math.max(1, Math.round(tw));
      tmp.height = Math.max(1, Math.round(th));
      tmp.getContext("2d").drawImage(bitmap, 0, 0, tmp.width, tmp.height);
      const pat = ctx.createPattern(tmp, "repeat");
      if (pat) {
        pat.setTransform(new DOMMatrix().translate(x0 * sx, y0 * sy));
        ctx.fillStyle = pat;
        ctx.fillRect(0, 0, cw, ch);
      }
    } else {
      for (let r = 0; r < rows; r++) {
        for (let c = 0; c < cols; c++) {
          ctx.drawImage(bitmap, (x0 + c * op.tw) * sx, (y0 + r * op.th) * sy, tw, th);
        }
      }
    }
  }
  ctx.restore();
}

// --- Assumed image paths -----------------------------------------------------

// The browser never sees absolute paths, so folder images are assumed to live
// in ~/Pictures. A path that starts with HOME_PREFIX is kept literal, so the
// copied command expands it in the user's shell.
const HOME_PREFIX = "$HOME/";

function isHomePath(p) {
  return typeof p === "string" && p.startsWith(HOME_PREFIX);
}

/** `$HOME/Pictures/<folder>/<rel>`, or `$HOME/Pictures/<rel>` when the folder is itself Pictures. */
export function assumedImagePath(folderName, relPath) {
  const rel = String(relPath).split("/").filter(Boolean).join("/");
  if (!folderName || folderName === "Pictures") return HOME_PREFIX + "Pictures/" + rel;
  return HOME_PREFIX + "Pictures/" + folderName + "/" + rel;
}

// --- Quoting -----------------------------------------------------------------

// Paths (anything with "/") are always quoted, so copied commands look the
// same whatever the file name.
function isSimpleToken(s) {
  return /^[A-Za-z0-9._:@%+=,-]+$/.test(s);
}

/** Escapes \ " $ ` for the inside of a POSIX double-quoted string. */
function dqEscape(s) {
  return String(s).replace(/[\\"$`]/g, (c) => "\\" + c);
}

/** Shell command line from argv; `style` "single" (default) or "double". */
function shellJoin(argv, style = "single") {
  return argv
    .map((a) => {
      // A home path is double-quoted so that $HOME still expands.
      if (isHomePath(a)) return `"${HOME_PREFIX}${dqEscape(a.slice(HOME_PREFIX.length))}"`;
      if (isSimpleToken(String(a))) return String(a);
      return style === "double" ? `"${dqEscape(a)}"` : shellQuote(a);
    })
    .join(" ");
}

/**
 * file:// URI for gsettings: percent-encodes everything except unreserved
 * characters and "/", so the result never needs shell or GVariant escaping.
 */
function fileUri(path) {
  const bytes = new TextEncoder().encode(String(path));
  let out = "file://";
  for (const b of bytes) {
    const c = String.fromCharCode(b);
    if (/[A-Za-z0-9\-._~/]/.test(c)) out += c;
    else out += "%" + b.toString(16).toUpperCase().padStart(2, "0");
  }
  return out;
}

/** GVariant string literal for a value made only of URI-safe characters, shell-quoted. */
function gvariantArg(s) {
  // Only [A-Za-z0-9-._~/%:#] reach here: no shell or GVariant escaping needed.
  return `"'${s}'"`;
}

/**
 * sway config `exec` argument. sway runs do_var_replacement() (`$$` -> `$`)
 * and unescape_string() (`\\` -> `\`) on the line before handing it to
 * `sh -c`, so double every backslash and dollar of the shell command, which
 * must use double-quoted words (sway's tokenizer treats `'` and `"` like a
 * shell does, so the parity of quotes stays intact).
 */
function swayExecEscape(shellCmd) {
  return String(shellCmd).replace(/\\/g, "\\\\").replace(/\$/g, "$$$$");
}

/**
 * sway `output ... bg <file>`: the file goes through split_args, strip_quotes,
 * unescape_string, then wordexp(3) (expand_path). We emit one double-quoted
 * token whose content, after sway's unescape, is the path with every shell
 * special character backslash-escaped for wordexp.
 */
function swayBgPath(path) {
  if (isHomePath(path)) return '"$HOME/' + swayBgChars(path.slice(HOME_PREFIX.length)) + '"';
  return '"' + swayBgChars(path) + '"';
}

function swayBgChars(path) {
  let out = "";
  for (const ch of String(path)) {
    if (/[A-Za-z0-9/._,:@+%=-]/.test(ch) || ch.codePointAt(0) >= 0x80) {
      out += ch;
    } else if (ch === "$") {
      out += "\\\\$$"; // wordexp \$, sway \\ -> \ and $$ -> $
    } else if (ch === '"' || ch === "\\") {
      out += "\\\\\\" + ch; // wordexp \" or \\ ; sway \\\" -> \" and \\\\ -> \\
    } else {
      out += "\\\\" + ch; // wordexp \c ; sway \\ -> \
    }
  }
  return out;
}

/** Hyprlang value: `#` must be doubled (a single `#` starts a comment). */
function hyprlangEscape(s) {
  return String(s).replace(/#/g, "##");
}

// --- Commands ---------------------------------------------------------------

/**
 * Validates a path for a backend/environment. Returns an error string or "".
 * Paths with control characters can't be written safely to any config file.
 */
function pathProblem(backendId, path) {
  if (!path) return "";
  if (/[\x00-\x1f\x7f]/.test(path)) return "the path contains control characters (e.g. a newline); rename the file";
  if (backendId === "plasma" && path.includes("'")) {
    return "plasma-apply-wallpaperimage refuses paths containing ' (single quote); rename the file";
  }
  if (backendId === "hyprpaper" && (/\s$/.test(path) || path.includes("{{"))) {
    return "hyprlang trims trailing spaces and treats {{ as an expression; rename the file";
  }
  return "";
}

/** argv (or null) for backends that are one command. */
function commandArgv(backendId, { imagePath, mode, color }) {
  const b = backendById(backendId);
  const c = normalizeHexColor(color);
  const exe = b.bin || b.id;
  switch (b.id) {
    case "swaybg": {
      const a = [exe];
      if (mode !== "solid_color" && imagePath) a.push("-i", imagePath, "-m", mode);
      a.push("-c", c);
      return a;
    }
    case "feh": {
      const a = [exe, b.modes[mode]];
      if (mode === "center" || mode === "fit") a.push("--image-bg", c);
      a.push(imagePath);
      return a;
    }
    case "xwallpaper":
      return [exe, "--output", "all", b.modes[mode], imagePath];
    case "swww": {
      if (mode === "solid_color") return [exe, "clear", c.slice(1)];
      const a = [exe, "img", "--resize", b.modes[mode].split(" ")[1]];
      if (mode === "fit" || mode === "center") a.push("--fill-color", c.slice(1));
      a.push(imagePath);
      return a;
    }
    case "plasma":
      return [exe, "--fill-mode", b.modes[mode], imagePath];
  }
}

/** Shell word that expands $HOME inside a GVariant string: "'file://$HOME/…'". */
function homeFileUriWord(p) {
  const encoded = fileUri("/" + p.slice(HOME_PREFIX.length)).slice("file://".length);
  return `"'file://$HOME${encoded}'"`;
}

function gsettingsLines({ imagePath, mode, color }) {
  const key = "org.gnome.desktop.background";
  const lines = [];
  if (mode !== "solid_color" && imagePath) {
    const uri = isHomePath(imagePath) ? homeFileUriWord(imagePath) : gvariantArg(fileUri(imagePath));
    lines.push(`gsettings set ${key} picture-uri ${uri}`);
    lines.push(`gsettings set ${key} picture-uri-dark ${uri}`);
  }
  lines.push(`gsettings set ${key} picture-options ${gvariantArg(backendById("gsettings").modes[mode])}`);
  lines.push(`gsettings set ${key} color-shading-type "'solid'"`);
  lines.push(`gsettings set ${key} primary-color ${gvariantArg(normalizeHexColor(color))}`);
  return lines.join("\n");
}

function hyprpaperConf({ imagePath, mode }) {
  return [
    "wallpaper {",
    "    monitor = ",
    `    path = ${hyprlangEscape(imagePath || "")}`,
    `    fit_mode = ${backendById("hyprpaper").modes[mode]}`,
    "}",
  ].join("\n");
}

/** The apply-now command text for the Command row. */
export function formatCommand(backendId, opts) {
  const b = backendById(backendId);
  const problem = pathProblem(backendId, opts.mode === "solid_color" ? "" : opts.imagePath);
  if (problem) return `# ${b.label}: ${problem}`;
  if (!b.modes[opts.mode]) return `# ${b.label} has no ${opts.mode.replace("_", " ")} mode`;
  if (b.id === "gsettings") return gsettingsLines(opts);
  if (b.id === "hyprpaper") return hyprpaperConf(opts);
  return shellJoin(commandArgv(backendId, opts));
}

/** What runs at login for a backend: argv, or null if it persists by itself. */
function autostartArgv(backendId, opts) {
  const b = backendById(backendId);
  if (b.id === "gsettings" || b.id === "plasma") return null;
  const exe = b.bin || b.id;
  if (b.id === "hyprpaper") return [exe];
  if (b.id === "swww") return [`${exe}-daemon`];
  return commandArgv(backendId, opts);
}

const LONG_RUNNING = new Set(["swaybg", "hyprpaper", "swww"]);

/**
 * Persistent-config snippet for `envId`. Returns { text, note }.
 */
export function formatSnippet(envId, backendId, opts) {
  const b = backendById(backendId);
  const env = envById(envId);
  if (b.id === "gsettings") return { text: "# gsettings stores the setting itself: nothing to add to autostart.", note: "" };
  if (b.id === "plasma") return { text: "# Plasma saves the wallpaper in its own config: nothing to add to autostart.", note: "" };
  const problem = pathProblem(backendId, opts.mode === "solid_color" ? "" : opts.imagePath);
  if (problem) return { text: `# ${problem}`, note: "" };
  if (!b.modes[opts.mode]) return { text: `# ${b.label} has no ${opts.mode.replace("_", " ")} mode`, note: "" };
  if (envId === "gnome") {
    return { text: "# GNOME has no layer-shell or X root window to draw on: use the gsettings backend.", note: "" };
  }

  const argv = autostartArgv(backendId, opts);
  const daemon = LONG_RUNNING.has(b.id);
  let note = env.file ? `Add to ${env.file}.` : "";
  if (b.id === "swww") note += " swww-daemon restores the last image it showed; run the Command once first.";
  if (b.id === "hyprpaper") note += " hyprpaper reads the wallpaper block from ~/.config/hypr/hyprpaper.conf.";

  switch (envId) {
    case "niri": {
      // spawn-at-startup runs without a shell, so $HOME needs `sh -c`.
      const words = argv.some(isHomePath) ? ["sh", "-c", shellJoin(argv)] : argv;
      return { text: "spawn-at-startup " + words.map(kdlQuote).join(" "), note };
    }
    case "sway-output": {
      if (b.id !== "swaybg") break; // only swaybg maps onto sway's own `output bg`
      const c = normalizeHexColor(opts.color);
      const text =
        opts.mode === "solid_color" || !opts.imagePath
          ? `output * bg ${c} solid_color`
          : `output * bg ${swayBgPath(opts.imagePath)} ${opts.mode} ${c}`;
      return { text, note: note + " sway spawns swaybg itself; apply with `swaymsg reload`." };
    }
    case "hyprland":
      return {
        text: `exec-once = ${hyprlangEscape(shellJoin(argv))}`,
        note: note + " Hyprland substitutes $variables you defined; keep them out of the path.",
      };
    case "river":
      return { text: `riverctl spawn ${shellQuote(shellJoin(argv))}`, note };
    case "i3":
      return {
        text: `${daemon ? "exec" : "exec_always"} --no-startup-id ${shellJoin(argv)}`,
        note: note + " i3 substitutes $variables you defined; keep them out of the path.",
      };
    case "x11":
    case "labwc":
    case "wayland":
    case "kde": {
      const fehNote = envId === "x11" && b.id === "feh" ? " feh also writes ~/.fehbg, so `~/.fehbg &` works too." : "";
      return { text: shellJoin(argv) + (daemon ? " &" : ""), note: note + fehNote };
    }
  }
  // sway (exec), and sway-output with a non-swaybg backend.
  const cmd = swayExecEscape(shellJoin(argv, "double"));
  const extra = envId === "sway-output" ? ` sway's own output bg only drives swaybg; using exec for ${b.label}.` : "";
  return { text: `${daemon ? "exec" : "exec_always"} ${cmd}`, note: note + extra };
}

/** Backend-appropriate "apply now" note. */
export function applyNote(backendId, mode) {
  const notes = {
    swaybg: "To apply now, run <code>pkill swaybg</code>, then the command (under sway, prefer <code>output … bg</code> + <code>swaymsg reload</code>).",
    feh: "Sets the X root window right away for every monitor, and writes <code>~/.fehbg</code> (add <code>--no-fehbg</code> to skip).",
    xwallpaper: "Sets the X root window right away; areas the image doesn't cover are black.",
    gsettings: "Takes effect immediately on every monitor and persists.",
    hyprpaper: "Save the block in <code>~/.config/hypr/hyprpaper.conf</code>, then restart hyprpaper. Areas the image doesn't cover are black.",
    swww: mode === "solid_color" ? "Needs <code>swww-daemon</code> running; fills the output with the colour." : "Needs <code>swww-daemon</code> running; switches with a transition.",
    plasma: "Takes effect immediately on all desktops and persists. Plasma fills uncovered areas with its own background setting (blur by default), not the colour here.",
  };
  return (notes[backendId] || "") + " md-wallpaper never runs these commands or edits your config.";
}

/** Label for the colour control, per backend. */
export function colorHint(backendId) {
  const b = backendById(backendId);
  if (b.color === "black") return `${b.label} always fills with black`;
  if (b.color === "plasma") return "Preview only: Plasma uses its own background setting";
  return `Background colour (${b.colorFlag})`;
}
