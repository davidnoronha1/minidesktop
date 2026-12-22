import { MODES, computePlacement, getBufferSize, normalizeHexColor } from "./swaybg-math.js";
import {
  BACKENDS,
  ENVIRONMENTS,
  applyNote,
  backendById,
  backendIncompatibility,
  colorHint,
  defaultBackend,
  envById,
  environmentForSession,
  formatCommand,
  formatSnippet,
  modeSupported,
  placement,
  renderOps,
  screenBounds,
} from "./backends.js";

const $ = (id) => document.getElementById(id);

const state = {
  dir: "",
  outputSource: "manual",
  outputs: [],
  selectedOutputIdx: 0,
  manualOutput: { name: "", logicalWidth: 1920, logicalHeight: 1080, scale: 1.0, bufferWidth: 1920, bufferHeight: 1080 },
  useManual: false,
  applyAll: false,
  swaybgFormats: [],
  swaybgFormatsCsv: "",
  color: "#1e1e2e",
  mode: "fill",
  recursive: false,
  images: [],
  activeIndex: -1,
  activeBitmap: null,
  activeImageW: 0,
  activeImageH: 0,
  activeLoadError: null,
  view: "grid",
  renderedReported: false,
  thumbObserver: null,
  activeTokens: [],
  loadSeq: 0,
  session: null,
  installed: {}, // backend id -> { available, bin }
  backend: "swaybg",
  env: "wayland",
  detectedEnv: "wayland",
};

function fmtBytes(bytes) {
  if (!Number.isFinite(bytes) || bytes <= 0) return "";
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}

function fileUrl(token) {
  if (window.aerogel && typeof window.aerogel.fileUrl === "function") {
    return window.aerogel.fileUrl(token);
  }
  return `${location.origin}/_aerogel/file/${token}`;
}

function activeOutput() {
  if (state.useManual || state.outputs.length === 0) {
    return state.manualOutput;
  }
  const idx = Math.max(0, Math.min(state.selectedOutputIdx, state.outputs.length - 1));
  return state.outputs[idx];
}

function effectiveOutputFlag() {
  if (state.applyAll) return null;
  const o = activeOutput();
  return o && o.name ? o.name : null;
}

function reportRendered() {
  if (state.renderedReported) return;
  state.renderedReported = true;
  fetch("/_mdwp/rendered").catch(() => {});
}

// --- Native bridge helper --------------------------------------------------

async function callNative(name, input) {
  if (!window.aerogel) {
    throw new Error("Aerogel bridge is unavailable");
  }
  await window.aerogel.ready;
  return await window.aerogel.call(name, input);
}

// --- Output UI -------------------------------------------------------------

function renderOutputControls() {
  const sel = $("output-select");
  const manual = $("manual-res");
  const applyAllWrap = $("apply-all-wrap");
  sel.innerHTML = "";

  for (let i = 0; i < state.outputs.length; i++) {
    const o = state.outputs[i];
    const opt = document.createElement("option");
    opt.value = String(i);
    const scaleTag = Math.abs(o.scale - 1) > 0.001 ? ` @${o.scale}x` : "";
    opt.textContent = `${o.name} · ${o.logicalWidth}×${o.logicalHeight}${scaleTag}`;
    sel.appendChild(opt);
  }

  const mOpt = document.createElement("option");
  mOpt.value = "manual";
  mOpt.textContent = state.outputs.length > 0 ? "Manual size…" : "Manual size";
  sel.appendChild(mOpt);

  if (state.useManual || state.outputs.length === 0) {
    sel.value = "manual";
    manual.classList.remove("hidden");
  } else {
    sel.value = String(state.selectedOutputIdx);
    manual.classList.add("hidden");
  }

  if (state.outputs.length > 1) {
    applyAllWrap.classList.remove("hidden");
    $("chk-apply-all").checked = state.applyAll;
  } else {
    applyAllWrap.classList.add("hidden");
  }

  $("manual-w").value = String(state.manualOutput.logicalWidth);
  $("manual-h").value = String(state.manualOutput.logicalHeight);
  $("manual-scale").value = String(state.manualOutput.scale);
}

function updateManualFromInputs() {
  const lw = Math.max(64, Math.min(16384, Math.round(Number($("manual-w").value) || 1920)));
  const lh = Math.max(64, Math.min(16384, Math.round(Number($("manual-h").value) || 1080)));
  const sc = Math.max(0.5, Math.min(4, Number($("manual-scale").value) || 1));
  const buf = getBufferSize(lw, lh, sc);
  state.manualOutput = {
    name: "",
    logicalWidth: lw,
    logicalHeight: lh,
    scale: sc,
    bufferWidth: buf.width,
    bufferHeight: buf.height,
  };
  if (state.view === "preview") refreshPreview();
}

async function refreshOutputs() {
  try {
    const resp = await fetch("/_mdwp/outputs");
    if (!resp.ok) return;
    const data = await resp.json();
    state.outputSource = data.outputSource || "manual";
    state.outputs = Array.isArray(data.outputs) ? data.outputs : [];
    state.useManual = state.outputs.length === 0;
    if (state.selectedOutputIdx >= state.outputs.length) state.selectedOutputIdx = 0;
    renderOutputControls();
    if (state.view === "preview") refreshPreview();
  } catch {
    // Keep existing outputs on failure.
  }
}

// --- Session, backend & environment controls ------------------------------

const SESSION_NAMES = {
  niri: "niri",
  sway: "sway",
  hyprland: "Hyprland",
  river: "river",
  labwc: "labwc",
  wayfire: "Wayfire",
  i3: "i3",
  gnome: "GNOME",
  kde: "KDE Plasma",
};

function renderSessionChip() {
  const s = state.session || {};
  const type = s.session_type === "x11" ? "X11" : s.session_type === "wayland" ? "Wayland" : "Unknown session";
  const comp = SESSION_NAMES[s.compositor] || "";
  const chip = $("session-chip");
  chip.textContent = comp ? `${type} · ${comp}` : type;
  chip.title = `Detected from the environment (XDG_SESSION_TYPE, XDG_CURRENT_DESKTOP, compositor sockets): ${chip.textContent}. Override with the Autostart menu below.`;
}

function renderBackendSelect() {
  const sel = $("backend-select");
  sel.innerHTML = "";
  for (const b of BACKENDS) {
    const opt = document.createElement("option");
    opt.value = b.id;
    const inst = state.installed[b.id];
    const tags = [];
    if (inst && !inst.available) tags.push("not installed");
    const why = backendIncompatibility(b.id, state.env);
    if (why) tags.push(why);
    opt.textContent = tags.length ? `${b.label} — ${tags.join(", ")}` : b.label;
    sel.appendChild(opt);
  }
  sel.value = state.backend;
}

function renderEnvSelect() {
  const sel = $("env-select");
  sel.innerHTML = "";
  for (const e of ENVIRONMENTS) {
    const opt = document.createElement("option");
    opt.value = e.id;
    opt.textContent = e.id === state.detectedEnv ? `${e.label} (detected)` : e.label;
    sel.appendChild(opt);
  }
  sel.value = state.env;
  $("config-label").title = `Autostart / config snippet for ${envById(state.env).label}`;
}

function binFor(id) {
  const inst = state.installed[id];
  return inst && inst.bin ? inst.bin : undefined;
}

function setBackend(id) {
  state.backend = backendById(id).id;
  if (!modeSupported(state.backend, state.mode)) state.mode = "fill";
  renderBackendSelect();
  updateModeCards();
  updateColorControl();
  if (state.view === "preview") refreshPreview();
}

function setEnv(id) {
  state.env = envById(id).id;
  renderEnvSelect();
  renderBackendSelect();
  if (state.view === "preview") refreshPreview();
}

function updateColorControl() {
  const b = backendById(state.backend);
  const ctl = $("color-control");
  ctl.title = colorHint(state.backend);
  const fixed = b.color === "black";
  ctl.classList.toggle("disabled", fixed);
  $("color-picker").disabled = fixed;
  $("color-hex").disabled = fixed;
}

function currentPlacementOpts() {
  return { color: state.color, screen: screenBounds(state.useManual ? null : state.outputs, activeOutput()) };
}

// --- Folder listing & lazy thumbnail grid ---------------------------------

async function loadFolder(preservePath) {
  const statusEl = $("grid-status");
  const grid = $("thumb-grid");
  statusEl.textContent = `Scanning ${state.dir}…`;
  statusEl.classList.remove("hidden");

  const prevTokens = state.activeTokens.slice();
  let res;
  try {
    res = await callNative("list_images", {
      dir: state.dir,
      recursive: state.recursive,
      supportedExts: state.swaybgFormatsCsv,
    });
  } catch (err) {
    statusEl.textContent = `Failed to list folder: ${err}`;
    return;
  }

  if (!res || !res.ok) {
    statusEl.textContent = (res && res.errorMsg) || "Could not read folder.";
    return;
  }

  // Materialize lazy array views into plain JS objects.
  const list = [];
  const newTokens = [];
  const len = res.images ? res.images.length : 0;
  for (let i = 0; i < len; i++) {
    const it = typeof res.images.at === "function" ? res.images.at(i) : res.images[i];
    if (!it) continue;
    const token = it.token;
    newTokens.push(token);
    list.push({
      path: it.path,
      relPath: it.relPath,
      name: it.name,
      token,
      format: it.format,
      width: it.width,
      height: it.height,
      size: Number(it.size || 0),
      swaybgOk: Boolean(it.swaybgOk),
    });
  }

  // Revoke tokens that are no longer referenced (ignore the currently displayed initial token).
  const keepSet = new Set(newTokens);
  const toRevoke = prevTokens.filter((t) => t && !keepSet.has(t));
  if (toRevoke.length > 0) {
    callNative("revoke_tokens", { tokens: toRevoke }).catch(() => {});
  }
  state.activeTokens = newTokens;
  state.dir = res.dir || state.dir;
  state.images = list;

  renderGrid(res.truncated);
  if (preservePath) {
    const found = state.images.findIndex((im) => im.path === preservePath);
    if (found >= 0) state.activeIndex = found;
  }
  if (state.view === "grid") {
    reportRendered();
  }
}

function renderGrid(truncated = false) {
  const grid = $("thumb-grid");
  const statusEl = $("grid-status");
  if (state.thumbObserver) {
    state.thumbObserver.disconnect();
    state.thumbObserver = null;
  }
  grid.innerHTML = "";

  if (state.images.length === 0) {
    statusEl.textContent = state.recursive
      ? `No images found in ${state.dir} (including subfolders).`
      : `No images found in ${state.dir}. Try enabling "Subfolders".`;
    statusEl.classList.remove("hidden");
    updateHeader();
    return;
  }

  if (truncated) {
    statusEl.textContent = `Showing first ${state.images.length} images.`;
    statusEl.classList.remove("hidden");
  } else {
    statusEl.classList.add("hidden");
  }

  const dpr = Math.min(window.devicePixelRatio || 1, 2);
  const observer = new IntersectionObserver(
    (entries) => {
      for (const entry of entries) {
        if (!entry.isIntersecting) continue;
        const card = entry.target;
        observer.unobserve(card);
        loadThumbnail(card, dpr);
      }
    },
    { root: $("view-grid"), rootMargin: "240px 0px" }
  );
  state.thumbObserver = observer;

  state.images.forEach((im, idx) => {
    const card = document.createElement("button");
    card.type = "button";
    card.className = "thumb-card";
    card.dataset.index = String(idx);
    card.title = im.path;

    const box = document.createElement("div");
    box.className = "thumb-box";

    const placeholder = document.createElement("span");
    placeholder.className = "thumb-placeholder";
    placeholder.textContent = im.format ? im.format.toUpperCase() : "IMG";
    box.appendChild(placeholder);

    const canvas = document.createElement("canvas");
    canvas.className = "hidden";
    box.appendChild(canvas);

    if (!im.swaybgOk) {
      const badge = document.createElement("span");
      badge.className = "thumb-badge";
      badge.textContent = "Not supported by swaybg";
      box.appendChild(badge);
    }

    const info = document.createElement("div");
    info.className = "thumb-info";

    const name = document.createElement("div");
    name.className = "thumb-name";
    name.textContent = state.recursive ? im.relPath : im.name;

    const meta = document.createElement("div");
    meta.className = "thumb-meta";
    const dimSpan = document.createElement("span");
    dimSpan.className = "thumb-dims";
    dimSpan.textContent = im.width > 0 && im.height > 0 ? `${im.width}×${im.height}` : "—";
    const fmtSpan = document.createElement("span");
    fmtSpan.textContent = (im.format || "?").toUpperCase();
    meta.append(dimSpan, fmtSpan);

    info.append(name, meta);
    card.append(box, info);

    card.addEventListener("click", () => openPreview(idx));
    grid.appendChild(card);
    observer.observe(card);
  });

  updateHeader();
}

async function loadThumbnail(card, dpr) {
  const idx = Number(card.dataset.index);
  const im = state.images[idx];
  if (!im || !im.token) return;

  const box = card.querySelector(".thumb-box");
  const placeholder = card.querySelector(".thumb-placeholder");
  const canvas = card.querySelector(".thumb-canvas") || card.querySelector("canvas");
  const targetW = Math.round(Math.max(240, (box.clientWidth || 220) * dpr));

  try {
    const resp = await fetch(fileUrl(im.token));
    if (!resp.ok) throw new Error(`HTTP ${resp.status}`);
    const blob = await resp.blob();

    let bmp;
    // Resize during decode so full multi-megapixel wallpapers never stay expanded in RAM.
    const opts = { imageOrientation: "from-image" };
    if (im.width > targetW) {
      opts.resizeWidth = targetW;
      opts.resizeQuality = "medium";
    }
    try {
      bmp = await createImageBitmap(blob, opts);
    } catch {
      // Fallback for SVG or browsers refusing resizeWidth on certain formats.
      bmp = await createImageBitmap(blob);
    }

    // If native header parser didn't know dimensions (e.g. exotic format), record them now.
    if ((im.width === 0 || im.height === 0) && bmp.width > 0 && bmp.height > 0 && !opts.resizeWidth) {
      im.width = bmp.width;
      im.height = bmp.height;
      const dimsEl = card.querySelector(".thumb-dims");
      if (dimsEl) dimsEl.textContent = `${im.width}×${im.height}`;
    }

    const cw = targetW;
    const ch = Math.round((cw * 10) / 16);
    canvas.width = cw;
    canvas.height = ch;
    const ctx = canvas.getContext("2d");
    // Draw thumbnail using aspect-fill centered inside the card box.
    const p = computePlacement("fill", bmp.width, bmp.height, cw, ch);
    ctx.fillStyle = state.color;
    ctx.fillRect(0, 0, cw, ch);
    ctx.drawImage(bmp, p.dx, p.dy, p.dw, p.dh);
    bmp.close();

    placeholder.classList.add("hidden");
    canvas.classList.remove("hidden");
  } catch {
    placeholder.textContent = "Cannot preview";
  }
}

// --- Preview view ----------------------------------------------------------

function buildModeCards() {
  const container = $("modes-grid");
  container.innerHTML = "";
  for (const m of MODES) {
    const btn = document.createElement("button");
    btn.type = "button";
    btn.className = "mode-card";
    btn.dataset.mode = m.id;

    const wrap = document.createElement("div");
    wrap.className = "mode-canvas-wrap";

    const frame = document.createElement("div");
    frame.className = "mode-frame";
    const canvas = document.createElement("canvas");
    frame.appendChild(canvas);
    wrap.appendChild(frame);

    const name = document.createElement("div");
    name.className = "mode-name";
    name.textContent = m.label;

    const desc = document.createElement("div");
    desc.className = "mode-desc";
    desc.textContent = m.desc;

    btn.append(wrap, name, desc);
    btn.addEventListener("click", () => selectMode(m.id));
    container.appendChild(btn);
  }
  updateModeCards();
}

// Shows each mode's real option for the current backend and disables the
// modes the backend can't do.
function updateModeCards() {
  const b = backendById(state.backend);
  for (const card of $("modes-grid").querySelectorAll(".mode-card")) {
    const m = MODES.find((x) => x.id === card.dataset.mode);
    const flag = b.modes[m.id];
    card.disabled = !flag;
    card.classList.toggle("unsupported", !flag);
    card.querySelector(".mode-desc").textContent = flag ? flag : `not in ${b.label}`;
    card.title = flag ? `${m.label}: ${m.desc} — ${b.label} ${flag}` : `${b.label} has no ${m.label.toLowerCase()} mode`;
  }
  updateModeCardSelection();
}

function updateModeCardSelection() {
  const modeInfo = MODES.find((m) => m.id === state.mode) || MODES[0];
  $("hero-mode-label").textContent = `${modeInfo.label} (${modeInfo.desc})`;
  for (const card of $("modes-grid").querySelectorAll(".mode-card")) {
    card.classList.toggle("active", card.dataset.mode === state.mode);
  }
}

function selectMode(modeId) {
  if (!modeSupported(state.backend, modeId)) return;
  state.mode = modeId;
  updateModeCardSelection();
  refreshPreview();
}

function setActiveBitmap(bmp, w, h) {
  if (state.activeBitmap && state.activeBitmap !== bmp) {
    try {
      state.activeBitmap.close();
    } catch {}
  }
  state.activeBitmap = bmp;
  state.activeImageW = w;
  state.activeImageH = h;
}

async function openPreview(index) {
  if (index < 0 || index >= state.images.length) return;
  state.activeIndex = index;
  state.view = "preview";
  state.activeLoadError = null;

  $("view-grid").classList.add("hidden");
  $("view-preview").classList.remove("hidden");
  $("btn-back").classList.remove("hidden");
  $("recursive-wrap").classList.add("hidden");
  $("btn-prev").disabled = index <= 0;
  $("btn-next").disabled = index >= state.images.length - 1;

  updateHeader();
  updateCommands();

  const im = state.images[index];
  const seq = ++state.loadSeq;
  setActiveBitmap(null, im.width, im.height);
  refreshPreview();

  try {
    const resp = await fetch(fileUrl(im.token));
    if (!resp.ok) throw new Error(`HTTP ${resp.status}`);
    const blob = await resp.blob();
    const bmp = await createImageBitmap(blob, { imageOrientation: "from-image" });
    if (seq !== state.loadSeq) {
      bmp.close();
      return;
    }
    im.width = bmp.width;
    im.height = bmp.height;
    setActiveBitmap(bmp, bmp.width, bmp.height);
  } catch (err) {
    if (seq !== state.loadSeq) return;
    state.activeLoadError = err ? String(err.message || err) : "Browser cannot decode image";
  }

  refreshPreview();
  reportRendered();
}

function showGrid() {
  state.view = "grid";
  $("view-preview").classList.add("hidden");
  $("view-grid").classList.remove("hidden");
  $("btn-back").classList.add("hidden");
  $("recursive-wrap").classList.remove("hidden");
  updateHeader();

  if (state.images.length <= 1 && state.dir) {
    // Launched straight into a single image; load its folder now when going back to grid.
    const curPath = state.images[0] ? state.images[0].path : null;
    loadFolder(curPath);
  }
}

function updateHeader() {
  const title = $("header-title");
  const sub = $("header-sub");
  if (state.view === "preview" && state.activeIndex >= 0 && state.images[state.activeIndex]) {
    const im = state.images[state.activeIndex];
    title.textContent = im.name;
    sub.textContent = state.images.length > 1 ? `${state.activeIndex + 1} / ${state.images.length}` : im.path;
  } else {
    title.textContent = state.dir || "md-wallpaper";
    sub.textContent = state.images.length > 0 ? `${state.images.length} image${state.images.length === 1 ? "" : "s"}` : "";
  }
}

function sizeFrameToOutput(frameEl, canvasEl, maxW, maxH, bufferW, bufferH) {
  const ratio = bufferW / bufferH;
  let w = maxW;
  let h = w / ratio;
  if (h > maxH) {
    h = maxH;
    w = h * ratio;
  }
  w = Math.max(40, Math.floor(w));
  h = Math.max(30, Math.floor(h));
  frameEl.style.width = `${w}px`;
  frameEl.style.height = `${h}px`;

  const dpr = Math.min(window.devicePixelRatio || 1, 2);
  const cw = Math.max(1, Math.round(w * dpr));
  const ch = Math.max(1, Math.round(h * dpr));
  if (canvasEl.width !== cw || canvasEl.height !== ch) {
    canvasEl.width = cw;
    canvasEl.height = ch;
  }
}

// Vertical space in the preview view taken by everything except the hero
// frame itself (mode cards, command panel, caption, chips, warnings, gaps,
// padding), measured rather than guessed so the frame always fits.
function heroOverhead(view, frame) {
  const px = (el, prop) => parseFloat(getComputedStyle(el)[prop]) || 0;
  const visible = (el) => el.offsetParent !== null || el.getClientRects().length > 0;
  let used = px(view, "paddingTop") + px(view, "paddingBottom");
  const viewKids = [...view.children].filter(visible);
  used += px(view, "rowGap") * Math.max(0, viewKids.length - 1);
  const top = view.querySelector(".preview-top");
  for (const kid of viewKids) {
    if (kid !== top) used += kid.offsetHeight;
  }
  if (top) {
    const topKids = [...top.children].filter(visible);
    used += px(top, "rowGap") * Math.max(0, topKids.length - 1);
    for (const kid of topKids) {
      if (!kid.contains(frame)) used += kid.offsetHeight;
    }
  }
  const wrap = frame.parentElement;
  if (wrap) {
    for (const kid of wrap.children) {
      if (kid !== frame && visible(kid)) used += kid.offsetHeight + px(wrap, "rowGap");
    }
  }
  // The frame's own border, plus a little breathing room.
  return used + px(frame, "borderTopWidth") + px(frame, "borderBottomWidth") + 4;
}

function drawHero() {
  const out = activeOutput();
  const bw = out.bufferWidth;
  const bh = out.bufferHeight;
  const frame = $("hero-frame");
  const canvas = $("hero-canvas");

  const view = $("view-preview");
  const viewH = view.clientHeight || window.innerHeight - 56;
  const maxW = Math.max(240, Math.min((view.clientWidth || window.innerWidth) - 120, 860));
  const maxH = Math.max(120, Math.min(viewH - heroOverhead(view, frame), 460));
  sizeFrameToOutput(frame, canvas, maxW, maxH, bw, bh);

  const pl = placement(state.backend, state.mode, state.activeImageW, state.activeImageH, out, currentPlacementOpts());
  renderOps(canvas, state.activeBitmap, pl, bw, bh);

  const label = $("hero-output-label");
  const scaleNote = Math.abs(out.scale - 1) > 0.001 ? `, scale ${out.scale} → ${bw}×${bh} buffer` : "";
  label.textContent = `${out.name || "Manual"} · ${out.logicalWidth}×${out.logicalHeight}${scaleNote}`;
}

function drawModeCards() {
  const out = activeOutput();
  const bw = out.bufferWidth;
  const bh = out.bufferHeight;
  for (const card of $("modes-grid").querySelectorAll(".mode-card")) {
    const modeId = card.dataset.mode;
    const frame = card.querySelector(".mode-frame");
    const canvas = card.querySelector("canvas");
    const maxW = Math.max(80, card.clientWidth - 16);
    const maxH = 82;
    sizeFrameToOutput(frame, canvas, maxW, maxH, bw, bh);
    const pl = placement(state.backend, modeId, state.activeImageW, state.activeImageH, out, currentPlacementOpts());
    renderOps(canvas, state.activeBitmap, pl, bw, bh);
  }
}

function redrawPreview() {
  if (state.view !== "preview") return;
  drawHero();
  drawModeCards();
}

// Text first (banners and commands change the panel heights), then size and
// draw the frames so the hero always fits the space that's actually left.
function refreshPreview() {
  if (state.view !== "preview") return;
  updateCommands();
  updateMetaAndWarnings();
  redrawPreview();
}

function updateMetaAndWarnings() {
  const metaBar = $("meta-bar");
  const warnBar = $("warnings-bar");
  metaBar.innerHTML = "";
  warnBar.innerHTML = "";

  const im = state.images[state.activeIndex];
  const out = activeOutput();
  const bw = out.bufferWidth;
  const bh = out.bufferHeight;

  if (im) {
    const addPill = (text) => {
      const s = document.createElement("span");
      s.className = "meta-pill";
      s.textContent = text;
      metaBar.appendChild(s);
    };
    if (state.activeImageW > 0 && state.activeImageH > 0) {
      addPill(`Image ${state.activeImageW}×${state.activeImageH}`);
    }
    if (im.format) addPill(im.format.toUpperCase());
    if (im.size > 0) addPill(fmtBytes(im.size));
    addPill(`Output ${bw}×${bh}${out.name ? ` (${out.name})` : ""}`);

    const backend = backendById(state.backend);
    if (!im.swaybgOk && backend.gdkPixbuf) {
      const b = document.createElement("div");
      b.className = "banner banner-danger";
      const supported = state.swaybgFormats.length > 0 ? state.swaybgFormats.join(", ") : "png, jpg";
      b.textContent = `swaybg cannot load ${im.format ? im.format.toUpperCase() : "this format"} with the installed gdk-pixbuf loaders. Supported: ${supported}. Convert to PNG or JPEG to use it.`;
      warnBar.appendChild(b);
    } else if (!im.swaybgOk) {
      const b = document.createElement("div");
      b.className = "banner";
      b.textContent = `${im.format ? im.format.toUpperCase() : "This format"} isn't loadable by swaybg here; md-wallpaper can't check whether ${backend.label} supports it.`;
      warnBar.appendChild(b);
    }

    if (state.activeLoadError && im.swaybgOk) {
      const b = document.createElement("div");
      b.className = "banner";
      b.textContent = `Browser cannot preview this format (${state.activeLoadError}), though swaybg supports ${im.format.toUpperCase()}.`;
      warnBar.appendChild(b);
    }

    if (state.mode !== "solid_color" && state.activeImageW > 0 && state.activeImageH > 0) {
      const p = computePlacement(state.mode, state.activeImageW, state.activeImageH, bw, bh);
      if (state.mode === "fill" || state.mode === "stretch" || state.mode === "fit") {
        const upX = bw / state.activeImageW;
        const upY = bh / state.activeImageH;
        const maxUp = state.mode === "fit" ? Math.min(upX, upY) : Math.max(upX, upY);
        if (maxUp >= 1.35) {
          const b = document.createElement("div");
          b.className = "banner";
          b.textContent = `Image (${state.activeImageW}×${state.activeImageH}) is smaller than the output (${bw}×${bh}) — ~${maxUp.toFixed(1)}× upscale may look blurry in ${state.mode} mode.`;
          warnBar.appendChild(b);
        }
      } else if (state.mode === "center") {
        const notes = [];
        if (state.activeImageW > bw || state.activeImageH > bh) {
          notes.push("larger than the output and will be cropped equally on each edge");
        }
        if (state.backend === "swaybg" && (Math.abs(p.dx - Math.round(p.dx)) > 0.01 || Math.abs(p.dy - Math.round(p.dy)) > 0.01)) {
          notes.push(`odd-size half-pixel offset (${p.dx}, ${p.dy}) as in swaybg`);
        }
        if (notes.length > 0) {
          const b = document.createElement("div");
          b.className = "banner";
          b.textContent = `Center: image is ${notes.join("; ")}.`;
          warnBar.appendChild(b);
        }
      }
    }
  }
}

function updateCommands() {
  const im = state.images[state.activeIndex];
  const b = backendById(state.backend);
  const outputName = b.perOutput ? effectiveOutputFlag() : null;
  const imagePath = im ? im.path : null;
  const opts = { outputName, imagePath, mode: state.mode, color: state.color, bin: binFor(state.backend) };
  $("cmd-shell").textContent = formatCommand(state.backend, opts);
  const snip = formatSnippet(state.env, state.backend, opts);
  $("cmd-config").textContent = snip.text;

  const note = $("cmd-note");
  note.innerHTML = applyNote(state.backend, state.mode);
  const extra = [];
  const why = backendIncompatibility(state.backend, state.env);
  if (why) extra.push(`${b.label}: ${why}.`);
  if (!b.perOutput && state.outputs.length > 1) extra.push(`${b.label} sets every monitor; the output choice only affects the preview.`);
  if (snip.note) extra.push(snip.note.trim());
  for (const t of extra) {
    const span = document.createElement("span");
    span.className = "cmd-note-extra";
    span.textContent = " " + t;
    note.appendChild(span);
  }
}

// --- Copy buttons ----------------------------------------------------------

async function copyFromEl(targetId, btn) {
  const el = $(targetId);
  const text = el.textContent || "";
  let ok = false;
  if (navigator.clipboard && navigator.clipboard.writeText) {
    try {
      await navigator.clipboard.writeText(text);
      ok = true;
    } catch {}
  }
  if (!ok) {
    // Fallback: select the text inside the <code> element.
    const range = document.createRange();
    range.selectNodeContents(el);
    const sel = window.getSelection();
    sel.removeAllRanges();
    sel.addRange(range);
    try {
      ok = document.execCommand("copy");
    } catch {}
  }
  const orig = btn.textContent;
  btn.textContent = ok ? "Copied" : "Selected";
  btn.classList.add("copied");
  setTimeout(() => {
    btn.textContent = orig;
    btn.classList.remove("copied");
  }, 1200);
}

// --- Event wiring & bootstrap ---------------------------------------------

function setColor(raw) {
  const hex = normalizeHexColor(raw);
  state.color = hex;
  $("color-picker").value = hex;
  $("color-hex").value = hex;
  if (state.view === "preview") refreshPreview();
}

function bindEvents() {
  $("btn-back").addEventListener("click", showGrid);
  $("btn-prev").addEventListener("click", () => {
    if (state.activeIndex > 0) openPreview(state.activeIndex - 1);
  });
  $("btn-next").addEventListener("click", () => {
    if (state.activeIndex < state.images.length - 1) openPreview(state.activeIndex + 1);
  });

  $("chk-recursive").addEventListener("change", (e) => {
    state.recursive = e.target.checked;
    loadFolder(null);
  });

  $("output-select").addEventListener("change", (e) => {
    if (e.target.value === "manual") {
      state.useManual = true;
      $("manual-res").classList.remove("hidden");
    } else {
      state.useManual = false;
      state.selectedOutputIdx = Number(e.target.value) || 0;
      $("manual-res").classList.add("hidden");
    }
    if (state.view === "preview") refreshPreview();
  });

  $("btn-refresh-outputs").addEventListener("click", refreshOutputs);
  $("backend-select").addEventListener("change", (e) => setBackend(e.target.value));
  $("env-select").addEventListener("change", (e) => setEnv(e.target.value));

  $("chk-apply-all").addEventListener("change", (e) => {
    state.applyAll = e.target.checked;
    updateCommands();
  });

  for (const id of ["manual-w", "manual-h", "manual-scale"]) {
    $(id).addEventListener("input", updateManualFromInputs);
  }

  $("color-picker").addEventListener("input", (e) => setColor(e.target.value));
  $("color-hex").addEventListener("change", (e) => setColor(e.target.value));

  for (const btn of document.querySelectorAll(".btn-copy")) {
    btn.addEventListener("click", () => copyFromEl(btn.dataset.target, btn));
  }

  window.addEventListener("resize", () => {
    if (state.view === "preview") redrawPreview();
  });

  window.addEventListener("keydown", (e) => {
    if (e.target && (e.target.tagName === "INPUT" || e.target.tagName === "SELECT")) return;
    if (e.ctrlKey || e.metaKey || e.altKey) return;
    if (state.view !== "preview") return;
    if (e.key === "Escape" || e.key === "b") showGrid();
    else if (e.key === "ArrowLeft" && state.activeIndex > 0) openPreview(state.activeIndex - 1);
    else if (e.key === "ArrowRight" && state.activeIndex < state.images.length - 1) openPreview(state.activeIndex + 1);
    else if (e.key === "c") copyFromEl("cmd-shell", $("copy-shell"));
    else if (e.key >= "1" && e.key <= String(MODES.length)) {
      selectMode(MODES[Number(e.key) - 1].id);
    }
  });
}

function formatFromPath(p) {
  const m = /\.([^./\\]+)$/.exec(p || "");
  return m ? m[1].toLowerCase() : "";
}

function isExtSupported(ext) {
  return state.swaybgFormats.some((f) => f.toLowerCase() === (ext || "").toLowerCase());
}

async function init() {
  buildModeCards();
  bindEvents();

  let info;
  try {
    const resp = await fetch("/_mdwp/init");
    info = await resp.json();
  } catch (err) {
    $("grid-status").textContent = `Failed to initialize: ${err}`;
    $("grid-status").classList.remove("hidden");
    return;
  }

  state.dir = info.dir || "";
  state.outputSource = info.outputSource || "manual";
  state.outputs = Array.isArray(info.outputs) ? info.outputs : [];
  state.useManual = state.outputs.length === 0;
  state.swaybgFormats = Array.isArray(info.swaybgFormats) ? info.swaybgFormats : [];
  state.swaybgFormatsCsv = info.swaybgFormatsCsv || "";
  setColor(info.defaultColor || "#1e1e2e");
  state.session = info.session || null;
  state.installed = {};
  for (const b of Array.isArray(info.backends) ? info.backends : []) {
    state.installed[b.id] = { available: Boolean(b.available), bin: b.bin };
  }
  state.detectedEnv = environmentForSession(state.session);
  state.env = state.detectedEnv;
  const avail = Object.fromEntries(Object.entries(state.installed).map(([k, v]) => [k, v.available]));
  state.backend = defaultBackend(state.env, avail);
  renderSessionChip();
  renderEnvSelect();
  renderBackendSelect();
  updateModeCards();
  updateColorControl();
  renderOutputControls();

  if (info.initialImage && info.initialToken) {
    const fmt = formatFromPath(info.initialImage);
    state.images = [
      {
        path: info.initialImage,
        relPath: info.initialImage.split("/").pop() || info.initialImage,
        name: info.initialImage.split("/").pop() || info.initialImage,
        token: info.initialToken,
        format: fmt,
        width: 0,
        height: 0,
        size: 0,
        swaybgOk: isExtSupported(fmt),
      },
    ];
    state.activeTokens = [info.initialToken];
    await openPreview(0);
    // Double-check true format/support via native scan in case magic bytes differ from extension.
    return;
  }

  if (Array.isArray(info.extraImages) && info.extraImages.length > 0) {
    state.images = info.extraImages.map((it) => ({
      path: it.path,
      relPath: it.name,
      name: it.name,
      token: it.token,
      format: it.format,
      width: 0,
      height: 0,
      size: Number(it.size || 0),
      swaybgOk: Boolean(it.swaybgOk),
    }));
    state.activeTokens = state.images.map((im) => im.token);
    renderGrid(false);
    reportRendered();
    return;
  }

  await loadFolder(null);
}

init();
