// Wallpaper panel: shows how the current image lands in each layout mode for a
// chosen resolution and setter, and prints the command and autostart line.
// It never runs a setter or edits a config file.

import { MODES, normalizeHexColor } from "./swaybg-math.js";
import {
  BACKENDS,
  ENVIRONMENTS,
  applyNote,
  backendById,
  backendIncompatibility,
  colorHint,
  envById,
  formatCommand,
  formatSnippet,
  isHomePath,
  modeSupported,
  placement,
  renderOps,
  screenBounds,
} from "./backends.js";
import { formatBytes } from "./imageinfo.js";
import { Button, html, useLayoutEffect, useRef } from "./ui/index.js";

const PREFS = "mdw.";
const FALLBACK_RES = { w: 1920, h: 1080 };
const PRESETS = [
  { w: 1920, h: 1080, label: "1080p" },
  { w: 2560, h: 1440, label: "1440p" },
  { w: 3840, h: 2160, label: "4K" },
  { w: 2560, h: 1080, label: "ultrawide" },
  { w: 3440, h: 1440, label: "ultrawide 1440p" },
  { w: 1366, h: 768, label: "" },
  { w: 1280, h: 800, label: "" },
  { w: 1080, h: 1920, label: "portrait" },
];

const state = {
  item: null,
  seq: 0,
  bitmap: null,
  imageW: 0,
  imageH: 0,
  loadError: null,
  mode: "fill",
  backend: "swaybg",
  env: "niri",
  color: "#1e1e2e",
  resKey: "screen",
  custom: { w: 1920, h: 1080 },
  copied: {}, // copy button label while it confirms, by target id
};

// Re-renders the app; set by initWallpaper().
let rerender = () => {};

function pref(name, fallback) {
  try {
    return localStorage.getItem(PREFS + name) ?? fallback;
  } catch {
    return fallback;
  }
}

function setPref(name, value) {
  try {
    localStorage.setItem(PREFS + name, value);
  } catch {}
}

/** The "this screen" size: CSS screen size times devicePixelRatio, else 1080p. */
export function screenResolution() {
  const dpr = window.devicePixelRatio || 1;
  const w = Math.round((screen.width || 0) * dpr);
  const h = Math.round((screen.height || 0) * dpr);
  return w > 0 && h > 0 ? { w, h, assumed: false } : { ...FALLBACK_RES, assumed: true };
}

/** Resolves the resolution dropdown to a { w, h } buffer size. */
function currentResolution() {
  if (state.resKey === "screen") return screenResolution();
  if (state.resKey === "custom") return state.custom;
  const [w, h] = state.resKey.split("x").map(Number);
  return { w, h };
}

function outputFor(res) {
  return { name: "", logicalWidth: res.w, logicalHeight: res.h, scale: 1, bufferWidth: res.w, bufferHeight: res.h };
}

// --- Controls -----------------------------------------------------------------

function setBackend(id) {
  state.backend = backendById(id).id;
  setPref("backend", state.backend);
  if (!modeSupported(state.backend, state.mode)) state.mode = "fill";
  rerender();
}

function setEnv(id) {
  state.env = envById(id).id;
  setPref("env", state.env);
  rerender();
}

function setColor(raw) {
  state.color = normalizeHexColor(raw);
  setPref("color", state.color);
  rerender();
}

function setResolution(key) {
  state.resKey = key;
  setPref("res", key);
  rerender();
}

function setCustomResolution(e) {
  const box = e.currentTarget.parentNode;
  const clamp = (v, fallback) => Math.max(64, Math.min(16384, Math.round(Number(v) || fallback)));
  const [wEl, hEl] = box.querySelectorAll("input");
  state.custom = { w: clamp(wEl.value, 1920), h: clamp(hEl.value, 1080) };
  setPref("custom", `${state.custom.w}x${state.custom.h}`);
  rerender();
}

async function copyFrom(targetId) {
  const el = document.getElementById(targetId);
  let ok = false;
  try {
    await navigator.clipboard.writeText(el.textContent || "");
    ok = true;
  } catch {
    const range = document.createRange();
    range.selectNodeContents(el);
    const sel = window.getSelection();
    sel.removeAllRanges();
    sel.addRange(range);
    try {
      ok = document.execCommand("copy");
    } catch {}
  }
  state.copied = { ...state.copied, [targetId]: ok ? "Copied" : "Selected" };
  rerender();
  setTimeout(() => {
    state.copied = { ...state.copied, [targetId]: "" };
    rerender();
  }, 1200);
}

// --- Modes ----------------------------------------------------------------------

/** Frame size for a buffer of bw x bh that fits in maxW x maxH. */
function fitFrame(frame, canvas, maxW, maxH, bw, bh) {
  const ratio = bh / bw;
  let w = maxW;
  let h = w * ratio;
  if (h > maxH) {
    h = maxH;
    w = h / ratio;
  }
  w = Math.max(40, Math.floor(w));
  h = Math.max(30, Math.floor(h));
  frame.style.width = `${w}px`;
  frame.style.height = `${h}px`;
  const dpr = Math.min(window.devicePixelRatio || 1, 2);
  canvas.width = Math.max(1, Math.round(w * dpr));
  canvas.height = Math.max(1, Math.round(h * dpr));
}

function selectMode(id) {
  if (!modeSupported(state.backend, id)) return;
  state.mode = id;
  rerender();
}

// --- Drawing --------------------------------------------------------------------

function screenFor(out) {
  return screenBounds(null, out);
}

function drawHero(root, out) {
  const frame = root.querySelector("#hero-frame");
  const canvas = root.querySelector("#hero-canvas");
  const stage = root.querySelector("#wp-stage");
  const maxW = Math.max(240, Math.min(stage.clientWidth - 40, 820));
  const maxH = Math.max(150, Math.min(window.innerHeight * 0.4, 420));
  fitFrame(frame, canvas, maxW, maxH, out.bufferWidth, out.bufferHeight);
  const pl = placement(state.backend, state.mode, state.imageW, state.imageH, out, { color: state.color, screen: screenFor(out) });
  renderOps(canvas, state.bitmap, pl, out.bufferWidth, out.bufferHeight);
}

function drawModeCards(root, out) {
  for (const card of root.querySelectorAll(".mode-card")) {
    const frame = card.querySelector(".mode-frame");
    const canvas = card.querySelector("canvas");
    fitFrame(frame, canvas, Math.max(80, card.clientWidth - 16), 90, out.bufferWidth, out.bufferHeight);
    const pl = placement(state.backend, card.dataset.mode, state.imageW, state.imageH, out, { color: state.color, screen: screenFor(out) });
    renderOps(canvas, state.bitmap, pl, out.bufferWidth, out.bufferHeight);
  }
}

function fmtDims(w, h) {
  return w > 0 && h > 0 ? `${w}×${h}` : "—";
}

function warnings(out) {
  if (!state.item) return [];
  if (state.loadError) {
    return [{ danger: true, text: `The browser cannot decode this image (${state.loadError}), so no preview is shown.` }];
  }
  const { mode, imageW, imageH } = state;
  const bw = out.bufferWidth;
  const bh = out.bufferHeight;
  if (mode === "solid_color" || !(imageW > 0)) return [];
  if (mode === "fill" || mode === "stretch" || mode === "fit") {
    const upX = bw / imageW;
    const upY = bh / imageH;
    const maxUp = mode === "fit" ? Math.min(upX, upY) : Math.max(upX, upY);
    if (maxUp >= 1.35) {
      return [{ text: `Image (${imageW}×${imageH}) is smaller than the output (${bw}×${bh}), ~${maxUp.toFixed(1)}× upscale may look blurry in ${mode} mode.` }];
    }
  } else if (mode === "center" && (imageW > bw || imageH > bh)) {
    return [{ text: "Center: the image is larger than the output and will be cropped equally on each edge." }];
  }
  return [];
}

/** The command, autostart snippet and notes for the current image. */
function commands() {
  const item = state.item;
  if (!item) return { shell: "", config: "", note: "", extra: [] };
  const b = backendById(state.backend);
  const opts = { outputName: null, imagePath: item.path, mode: state.mode, color: state.color };
  const snip = formatSnippet(state.env, state.backend, opts);
  const extra = [
    isHomePath(item.path)
      ? `Assumed path: ${item.path}. Images from a folder or opened by hand are assumed to live in ~/Pictures, so copy the file there or edit the path.`
      : `Image path: ${item.path} (from the command line).`,
  ];
  const why = backendIncompatibility(state.backend, state.env);
  if (why) extra.push(`${b.label}: ${why}.`);
  if (!b.perOutput) extra.push(`${b.label} sets every monitor; the commands here omit the output name.`);
  if (snip.note) extra.push(snip.note.trim());
  // applyNote is trusted, static HTML; everything derived from the user's file names is text.
  return { shell: formatCommand(state.backend, opts), config: snip.text, note: applyNote(state.backend, state.mode), extra };
}

// --- Component ------------------------------------------------------------------

function CopyButton({ id, target }) {
  const label = state.copied[target];
  return html`<${Button} id=${id} class=${label ? "btn-copy copied" : "btn-copy"} onClick=${() => copyFrom(target)}>${label || "Copy"}<//>`;
}

export function WallpaperView({ active, onBack }) {
  const root = useRef(null);
  const out = outputFor(currentResolution());
  const b = backendById(state.backend);
  const modeInfo = MODES.find((m) => m.id === state.mode) || MODES[0];
  const screenRes = screenResolution();
  const cmd = commands();
  const item = state.item;
  const pills = item
    ? [
        `Image ${fmtDims(state.imageW, state.imageH)}`,
        item.format && item.format.toUpperCase(),
        item.size > 0 && formatBytes(item.size),
        `Output ${out.bufferWidth}×${out.bufferHeight}`,
      ].filter(Boolean)
    : [];

  // Canvases are drawn after every render, once the view has its size.
  useLayoutEffect(() => {
    if (!active || !state.item) return;
    drawHero(root.current, out);
    drawModeCards(root.current, out);
  });

  return html`<main id="view-wallpaper" class="view" hidden=${!active} ref=${root}>
    <div class="viewer-bar">
      <${Button} id="btn-wp-back" variant="ghost" title="Back to the image (Esc)" onClick=${onBack}>← Image<//>
      <span id="wp-title" class="wp-title">${item?.name}</span>
    </div>
    <div id="wp-stage" class="wp-stage">
      <div class="hero-frame-wrap">
        <div id="hero-frame" class="monitor-frame"><canvas id="hero-canvas"></canvas></div>
        <div class="hero-caption">
          <span id="hero-mode-label">${`${modeInfo.label} (${modeInfo.desc})`}</span>
          <span id="hero-output-label" class="muted">${`${out.bufferWidth}×${out.bufferHeight} output`}</span>
        </div>
      </div>
      <div id="meta-bar" class="meta-bar">${pills.map((text) => html`<span class="meta-pill">${text}</span>`)}</div>
      <div id="warnings-bar" class="warnings-bar">
        ${warnings(out).map((w) => html`<div class=${w.danger ? "banner banner-danger" : "banner"}>${w.text}</div>`)}
      </div>
    </div>

    <section class="modes-strip" aria-label="Wallpaper modes">
      <div id="modes-grid" class="modes-grid">
        ${MODES.map((m) => {
          const option = b.modes[m.id];
          return html`<button key=${m.id} type="button" data-mode=${m.id} disabled=${!option}
            class=${`mode-card${option ? "" : " unsupported"}${m.id === state.mode ? " active" : ""}`}
            title=${option ? `${m.label}: ${m.desc} — ${b.label} ${option}` : `${b.label} has no ${m.label.toLowerCase()} mode`}
            onClick=${() => selectMode(m.id)}>
            <div class="mode-frame"><canvas></canvas></div>
            <div class="mode-name">${m.label}</div>
            <div class="mode-desc">${option || `not in ${b.label}`}</div>
          </button>`;
        })}
      </div>
    </section>

    <section class="controls" aria-label="Output and setter">
      <label class="field" title="Output size the layouts are drawn for (device pixels)">
        <span>Resolution</span>
        <select id="res-select" aria-label="Resolution" value=${state.resKey} onChange=${(e) => setResolution(e.target.value)}>
          <option value="screen">${`This screen · ${screenRes.w}×${screenRes.h}${screenRes.assumed ? " (assumed 1080p)" : ""}`}</option>
          ${PRESETS.map((p) => html`<option value=${`${p.w}x${p.h}`}>${`${p.w}×${p.h}${p.label ? ` · ${p.label}` : ""}`}</option>`)}
          <option value="custom">Custom…</option>
        </select>
      </label>
      <div id="res-custom" class="custom-res" hidden=${state.resKey !== "custom"}>
        <input id="res-w" type="number" min="64" max="16384" aria-label="Width" value=${state.custom.w} onChange=${setCustomResolution} />
        <span>×</span>
        <input id="res-h" type="number" min="64" max="16384" aria-label="Height" value=${state.custom.h} onChange=${setCustomResolution} />
      </div>
      <label class="field" title="Wallpaper setter (installed ones are never run)">
        <span>Setter</span>
        <select id="backend-select" aria-label="Wallpaper setter" value=${state.backend} onChange=${(e) => setBackend(e.target.value)}>
          ${BACKENDS.map((x) => {
            const why = backendIncompatibility(x.id, state.env);
            return html`<option value=${x.id}>${why ? `${x.label} — ${why}` : x.label}</option>`;
          })}
        </select>
      </label>
      <label id="color-control" class=${`color-control field${b.color === "black" ? " disabled" : ""}`} title=${colorHint(state.backend)}>
        <span>Colour</span>
        <span class="color-inputs">
          <input id="color-picker" type="color" aria-label="Background color" disabled=${b.color === "black"} value=${state.color} onInput=${(e) => setColor(e.target.value)} />
          <input id="color-hex" type="text" maxlength="7" spellcheck=${false} aria-label="Background hex color" disabled=${b.color === "black"} value=${state.color} onChange=${(e) => setColor(e.target.value)} />
        </span>
      </label>
    </section>

    <section class="command-panel">
      <div class="cmd-row">
        <span class="cmd-label">Command</span>
        <code id="cmd-shell" class="cmd-code" tabindex="0">${cmd.shell}</code>
        <${CopyButton} id="copy-shell" target="cmd-shell" />
      </div>
      <div class="cmd-row">
        <span id="config-label" class="cmd-label" title=${`Autostart / config snippet for ${envById(state.env).label}`}>Autostart</span>
        <select id="env-select" class="cmd-select" aria-label="Autostart / config environment" title="Where the snippet goes" value=${state.env} onChange=${(e) => setEnv(e.target.value)}>
          ${ENVIRONMENTS.map((e) => html`<option value=${e.id}>${e.label}</option>`)}
        </select>
        <code id="cmd-config" class="cmd-code" tabindex="0">${cmd.config}</code>
        <${CopyButton} id="copy-config" target="cmd-config" />
      </div>
      <p id="cmd-note" class="cmd-note">
        <span dangerouslySetInnerHTML=${{ __html: cmd.note }}></span>
        ${cmd.extra.map((text) => html`<span class="cmd-note-extra">${` ${text}`}</span>`)}
      </p>
    </section>
  </main>`;
}

/** Shows the wallpaper panel for `item`, decoding it once. */
export async function openWallpaper(item) {
  const seq = ++state.seq;
  state.item = item;
  state.loadError = null;
  state.bitmap?.close?.();
  state.bitmap = null;
  state.imageW = item.dims?.width || 0;
  state.imageH = item.dims?.height || 0;
  rerender();
  try {
    const file = await item.getFile();
    const bmp = await createImageBitmap(file, { imageOrientation: "from-image" });
    if (seq !== state.seq) {
      bmp.close();
      return;
    }
    state.bitmap = bmp;
    state.imageW = bmp.width;
    state.imageH = bmp.height;
  } catch (err) {
    if (seq !== state.seq) return;
    state.loadError = err ? String(err.message || err) : "unknown error";
  }
  rerender();
}

export function closeWallpaper() {
  state.seq++;
  state.bitmap?.close?.();
  state.bitmap = null;
}

// --- Setup ----------------------------------------------------------------------

/** Restores remembered choices. Call once, with the app's render function. */
export function initWallpaper(render) {
  rerender = render;
  state.backend = backendById(pref("backend", "swaybg")).id;
  state.env = envById(pref("env", "niri")).id;
  state.color = normalizeHexColor(pref("color", "#1e1e2e"));
  state.resKey = pref("res", "screen");
  const [cw, ch] = pref("custom", "1920x1080").split("x").map(Number);
  state.custom = { w: cw || 1920, h: ch || 1080 };
}

/** Keyboard shortcuts active while the panel is visible. Returns true if handled. */
export function wallpaperKey(key) {
  if (key === "c") {
    document.getElementById("copy-shell").click();
    return true;
  }
  const n = Number(key);
  if (Number.isInteger(n) && n >= 1 && n <= MODES.length) {
    selectMode(MODES[n - 1].id);
    return true;
  }
  return false;
}
