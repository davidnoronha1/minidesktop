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

const $ = (id) => document.getElementById(id);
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
};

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

function renderResolutionSelect() {
  const sel = $("res-select");
  const screenRes = screenResolution();
  const opts = [
    { value: "screen", text: `This screen · ${screenRes.w}×${screenRes.h}${screenRes.assumed ? " (assumed 1080p)" : ""}` },
    ...PRESETS.map((p) => ({ value: `${p.w}x${p.h}`, text: `${p.w}×${p.h}${p.label ? ` · ${p.label}` : ""}` })),
    { value: "custom", text: "Custom…" },
  ];
  sel.replaceChildren(
    ...opts.map((o) => {
      const el = document.createElement("option");
      el.value = o.value;
      el.textContent = o.text;
      return el;
    })
  );
  sel.value = state.resKey;
  const custom = state.resKey === "custom";
  $("res-custom").hidden = !custom;
  $("res-w").value = String(state.custom.w);
  $("res-h").value = String(state.custom.h);
}

function renderBackendSelect() {
  const sel = $("backend-select");
  sel.replaceChildren(
    ...BACKENDS.map((b) => {
      const opt = document.createElement("option");
      opt.value = b.id;
      const why = backendIncompatibility(b.id, state.env);
      opt.textContent = why ? `${b.label} — ${why}` : b.label;
      return opt;
    })
  );
  sel.value = state.backend;
}

function renderEnvSelect() {
  const sel = $("env-select");
  sel.replaceChildren(
    ...ENVIRONMENTS.map((e) => {
      const opt = document.createElement("option");
      opt.value = e.id;
      opt.textContent = e.label;
      return opt;
    })
  );
  sel.value = state.env;
  $("config-label").title = `Autostart / config snippet for ${envById(state.env).label}`;
}

function updateColorControl() {
  const b = backendById(state.backend);
  const fixed = b.color === "black";
  $("color-control").classList.toggle("disabled", fixed);
  $("color-control").title = colorHint(state.backend);
  $("color-picker").disabled = fixed;
  $("color-hex").disabled = fixed;
}

function setBackend(id) {
  state.backend = backendById(id).id;
  setPref("backend", state.backend);
  if (!modeSupported(state.backend, state.mode)) state.mode = "fill";
  renderBackendSelect();
  updateColorControl();
  renderModeCards();
  refresh();
}

function setEnv(id) {
  state.env = envById(id).id;
  setPref("env", state.env);
  renderEnvSelect();
  renderBackendSelect();
  refresh();
}

function setColor(raw) {
  state.color = normalizeHexColor(raw);
  setPref("color", state.color);
  $("color-picker").value = state.color;
  $("color-hex").value = state.color;
  refresh();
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

function renderModeCards() {
  const container = $("modes-grid");
  if (container.children.length === 0) {
    for (const m of MODES) {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "mode-card";
      btn.dataset.mode = m.id;
      const frame = document.createElement("div");
      frame.className = "mode-frame";
      frame.appendChild(document.createElement("canvas"));
      const name = document.createElement("div");
      name.className = "mode-name";
      name.textContent = m.label;
      const desc = document.createElement("div");
      desc.className = "mode-desc";
      btn.append(frame, name, desc);
      btn.addEventListener("click", () => selectMode(m.id));
      container.appendChild(btn);
    }
  }
  const b = backendById(state.backend);
  for (const card of container.querySelectorAll(".mode-card")) {
    const m = MODES.find((x) => x.id === card.dataset.mode);
    const option = b.modes[m.id];
    card.disabled = !option;
    card.classList.toggle("unsupported", !option);
    card.querySelector(".mode-desc").textContent = option ? option : `not in ${b.label}`;
    card.title = option ? `${m.label}: ${m.desc} — ${b.label} ${option}` : `${b.label} has no ${m.label.toLowerCase()} mode`;
    card.classList.toggle("active", m.id === state.mode);
  }
  const modeInfo = MODES.find((m) => m.id === state.mode) || MODES[0];
  $("hero-mode-label").textContent = `${modeInfo.label} (${modeInfo.desc})`;
}

function selectMode(id) {
  if (!modeSupported(state.backend, id)) return;
  state.mode = id;
  renderModeCards();
  refresh();
}

// --- Drawing --------------------------------------------------------------------

function screenFor(out) {
  return screenBounds(null, out);
}

function drawHero(out) {
  const frame = $("hero-frame");
  const canvas = $("hero-canvas");
  const stage = $("wp-stage");
  const maxW = Math.max(240, Math.min(stage.clientWidth - 40, 820));
  const maxH = Math.max(150, Math.min(window.innerHeight * 0.4, 420));
  fitFrame(frame, canvas, maxW, maxH, out.bufferWidth, out.bufferHeight);
  const pl = placement(state.backend, state.mode, state.imageW, state.imageH, out, { color: state.color, screen: screenFor(out) });
  renderOps(canvas, state.bitmap, pl, out.bufferWidth, out.bufferHeight);
}

function drawModeCards(out) {
  for (const card of $("modes-grid").querySelectorAll(".mode-card")) {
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

function renderMeta(out) {
  const item = state.item;
  const metaBar = $("meta-bar");
  const warnBar = $("warnings-bar");
  metaBar.replaceChildren();
  warnBar.replaceChildren();
  const pill = (text) => {
    const s = document.createElement("span");
    s.className = "meta-pill";
    s.textContent = text;
    metaBar.appendChild(s);
  };
  const banner = (text, danger = false) => {
    const b = document.createElement("div");
    b.className = danger ? "banner banner-danger" : "banner";
    b.textContent = text;
    warnBar.appendChild(b);
  };

  pill(`Image ${fmtDims(state.imageW, state.imageH)}`);
  if (item.format) pill(item.format.toUpperCase());
  if (item.size > 0) pill(formatBytes(item.size));
  pill(`Output ${out.bufferWidth}×${out.bufferHeight}`);

  if (state.loadError) {
    banner(`The browser cannot decode this image (${state.loadError}), so no preview is shown.`, true);
    return;
  }
  if (state.mode !== "solid_color" && state.imageW > 0) {
    const bw = out.bufferWidth;
    const bh = out.bufferHeight;
    if (state.mode === "fill" || state.mode === "stretch" || state.mode === "fit") {
      const upX = bw / state.imageW;
      const upY = bh / state.imageH;
      const maxUp = state.mode === "fit" ? Math.min(upX, upY) : Math.max(upX, upY);
      if (maxUp >= 1.35) {
        banner(`Image (${state.imageW}×${state.imageH}) is smaller than the output (${bw}×${bh}), ~${maxUp.toFixed(1)}× upscale may look blurry in ${state.mode} mode.`);
      }
    } else if (state.mode === "center" && (state.imageW > bw || state.imageH > bh)) {
      banner("Center: the image is larger than the output and will be cropped equally on each edge.");
    }
  }
}

function renderCommands() {
  const item = state.item;
  const b = backendById(state.backend);
  const opts = { outputName: null, imagePath: item.path, mode: state.mode, color: state.color };
  $("cmd-shell").textContent = formatCommand(state.backend, opts);
  const snip = formatSnippet(state.env, state.backend, opts);
  $("cmd-config").textContent = snip.text;

  const pathNote = isHomePath(item.path)
    ? `Assumed path: ${item.path}. Images from a folder or opened by hand are assumed to live in ~/Pictures, so copy the file there or edit the path.`
    : `Image path: ${item.path} (from the command line).`;
  // applyNote is trusted, static HTML; everything derived from the user's
  // file names goes in as text.
  const note = $("cmd-note");
  note.innerHTML = applyNote(state.backend, state.mode);
  const extra = [pathNote];
  const why = backendIncompatibility(state.backend, state.env);
  if (why) extra.push(`${b.label}: ${why}.`);
  if (!b.perOutput) extra.push(`${b.label} sets every monitor; the commands here omit the output name.`);
  if (snip.note) extra.push(snip.note.trim());
  for (const t of extra) {
    const span = document.createElement("span");
    span.className = "cmd-note-extra";
    span.textContent = " " + t;
    note.appendChild(span);
  }
}

/** Redraws everything for the current image; cheap enough to call on any change. */
function refresh() {
  if (!state.item) return;
  const out = outputFor(currentResolution());
  renderCommands();
  renderMeta(out);
  drawHero(out);
  drawModeCards(out);
  $("hero-output-label").textContent = `${out.bufferWidth}×${out.bufferHeight} output`;
  $("wp-title").textContent = state.item.name;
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
  renderModeCards();
  refresh();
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
  refresh();
}

export function closeWallpaper() {
  state.seq++;
  state.bitmap?.close?.();
  state.bitmap = null;
}

// --- Setup ----------------------------------------------------------------------

/** Restores remembered choices and wires the controls. Call once. */
export function initWallpaper({ copyFrom }) {
  state.backend = backendById(pref("backend", "swaybg")).id;
  state.env = envById(pref("env", "niri")).id;
  state.color = normalizeHexColor(pref("color", "#1e1e2e"));
  const savedRes = pref("res", "screen");
  state.resKey = savedRes;
  const [cw, ch] = pref("custom", "1920x1080").split("x").map(Number);
  state.custom = { w: cw || 1920, h: ch || 1080 };

  renderResolutionSelect();
  renderBackendSelect();
  renderEnvSelect();
  updateColorControl();
  $("color-picker").value = state.color;
  $("color-hex").value = state.color;

  $("res-select").addEventListener("change", (e) => {
    state.resKey = e.target.value;
    setPref("res", state.resKey);
    renderResolutionSelect();
    refresh();
  });
  for (const id of ["res-w", "res-h"]) {
    $(id).addEventListener("change", () => {
      const w = Math.max(64, Math.min(16384, Math.round(Number($("res-w").value) || 1920)));
      const h = Math.max(64, Math.min(16384, Math.round(Number($("res-h").value) || 1080)));
      state.custom = { w, h };
      setPref("custom", `${w}x${h}`);
      refresh();
    });
  }
  $("backend-select").addEventListener("change", (e) => setBackend(e.target.value));
  $("env-select").addEventListener("change", (e) => setEnv(e.target.value));
  $("color-picker").addEventListener("input", (e) => setColor(e.target.value));
  $("color-hex").addEventListener("change", (e) => setColor(e.target.value));
  $("copy-shell").addEventListener("click", (e) => copyFrom("cmd-shell", e.currentTarget));
  $("copy-config").addEventListener("click", (e) => copyFrom("cmd-config", e.currentTarget));
  window.addEventListener("resize", () => {
    if (state.item && !$("view-wallpaper").hidden) refresh();
  });
  renderModeCards();
}

/** Keyboard shortcuts active while the panel is visible. Returns true if handled. */
export function wallpaperKey(key) {
  if (key === "c") {
    $("copy-shell").click();
    return true;
  }
  const n = Number(key);
  if (Number.isInteger(n) && n >= 1 && n <= MODES.length) {
    selectMode(MODES[n - 1].id);
    return true;
  }
  return false;
}
