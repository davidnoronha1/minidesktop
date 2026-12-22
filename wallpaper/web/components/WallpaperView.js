// Wallpaper panel: shows how the current image lands in each layout mode for a chosen resolution
// and setter, and prints the command and autostart line. It never runs a setter or edits a config.

import { Button, Select, html, useEvent, useLayoutEffect, useRef, useState } from "../ui/index.js";
import { MODES, normalizeHexColor } from "../swaybg-math.js";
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
} from "../backends.js";
import { formatBytes } from "../imageinfo.js";
import { screenResolution } from "../screen.js";
import { decodeBitmap } from "../tiff.js";

const PREFS = "mdw.";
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

function fmtDims(w, h) {
  return w > 0 && h > 0 ? `${w}×${h}` : "—";
}

function warnings({ item, loadError, mode, imageW, imageH }, out) {
  if (!item) return [];
  if (loadError) {
    return [{ danger: true, text: `The browser cannot decode this image (${loadError}), so no preview is shown.` }];
  }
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
function commands({ item, backend, env, mode, color }) {
  if (!item) return { shell: "", config: "", note: "", extra: [] };
  const b = backendById(backend);
  const opts = { outputName: null, imagePath: item.path, mode: mode, color: color };
  const snip = formatSnippet(env, backend, opts);
  const extra = [
    isHomePath(item.path)
      ? `Assumed path: ${item.path}. Images from a folder or opened by hand are assumed to live in ~/Pictures, so copy the file there or edit the path.`
      : `Image path: ${item.path} (from the command line).`,
  ];
  const why = backendIncompatibility(backend, env);
  if (why) extra.push(`${b.label}: ${why}.`);
  if (!b.perOutput) extra.push(`${b.label} sets every monitor; the commands here omit the output name.`);
  if (snip.note) extra.push(snip.note.trim());
  // applyNote is trusted, static HTML; everything derived from the user's file names is text.
  return { shell: formatCommand(backend, opts), config: snip.text, note: applyNote(backend, mode), extra };
}

/** A choice remembered in localStorage. `parse` turns the stored string back into the value. */
function usePref(name, fallback, parse = (v) => v, format = (v) => v) {
  const [value, setValue] = useState(() => {
    let stored = null;
    try {
      stored = localStorage.getItem(PREFS + name);
    } catch {}
    return parse(stored ?? fallback);
  });
  const store = (next) => {
    setValue(next);
    try {
      localStorage.setItem(PREFS + name, format(next));
    } catch {}
  };
  return [value, store];
}

const parseSize = (text) => {
  const [w, h] = text.split("x").map(Number);
  return { w: w || 1920, h: h || 1080 };
};

/** Decodes `item` for the previews; null while it is not wanted. */
function useBitmap(item) {
  const [decoded, setDecoded] = useState({ item: null, bitmap: null, error: null });
  useLayoutEffect(() => {
    if (!item) return undefined;
    let live = true;
    let bitmap = null;
    (async () => {
      try {
        const image = await decodeBitmap(item);
        bitmap = image.bitmap;
        if (live) setDecoded({ item, ...image, error: null });
        else bitmap.close();
      } catch (err) {
        if (live) setDecoded({ item, bitmap: null, error: String(err?.message || err) });
      }
    })();
    return () => {
      live = false;
      bitmap?.close();
    };
  }, [item]);
  return decoded.item === item ? decoded : { bitmap: null, error: null };
}

/** Draws one layout into the frame and canvas of `ref`'s element. */
function useLayoutPreview(ref, active, size, { bitmap, imageW, imageH, backend, mode, color, out }) {
  useLayoutEffect(() => {
    if (!active) return;
    const { maxW, maxH, frame, canvas } = size(ref.current);
    fitFrame(frame, canvas, maxW, maxH, out.bufferWidth, out.bufferHeight);
    const pl = placement(backend, mode, imageW, imageH, out, { color, screen: screenBounds(null, out) });
    renderOps(canvas, bitmap, pl, out.bufferWidth, out.bufferHeight, imageW);
  });
}

function HeroPreview({ active, modeLabel, draw }) {
  const root = useRef(null);
  useLayoutPreview(root, active, (el) => ({
    maxW: Math.max(240, Math.min(el.parentNode.clientWidth - 40, 820)),
    maxH: Math.max(150, Math.min(window.innerHeight * 0.4, 420)),
    frame: el.querySelector(".monitor-frame"),
    canvas: el.querySelector("canvas"),
  }), draw);
  return html`<div class="hero-frame-wrap" ref=${root}>
    <div id="hero-frame" class="monitor-frame"><canvas id="hero-canvas"></canvas></div>
    <div class="hero-caption">
      <span id="hero-mode-label">${modeLabel}</span>
      <span id="hero-output-label" class="muted">${`${draw.out.bufferWidth}×${draw.out.bufferHeight} output`}</span>
    </div>
  </div>`;
}

function ModeCard({ info, option, backendLabel, selected, active, draw, onSelect }) {
  const root = useRef(null);
  useLayoutPreview(root, active, (card) => ({
    maxW: Math.max(80, card.clientWidth - 16),
    maxH: 90,
    frame: card.querySelector(".mode-frame"),
    canvas: card.querySelector("canvas"),
  }), draw);
  return html`<button ref=${root} type="button" data-mode=${info.id} disabled=${!option}
    class=${`mode-card${option ? "" : " unsupported"}${selected ? " active" : ""}`}
    title=${option ? `${info.label}: ${info.desc} — ${backendLabel} ${option}` : `${backendLabel} has no ${info.label.toLowerCase()} mode`}
    onClick=${onSelect}>
    <div class="mode-frame"><canvas></canvas></div>
    <div class="mode-name">${info.label}</div>
    <div class="mode-desc">${option || `not in ${backendLabel}`}</div>
  </button>`;
}

/** A command or config line with its copy button. */
function CommandRow({ label, labelId, title, codeId, buttonId, buttonRef, text, children }) {
  const code = useRef(null);
  const [copied, setCopied] = useState("");
  const copy = async () => {
    let ok = false;
    try {
      await navigator.clipboard.writeText(code.current.textContent || "");
      ok = true;
    } catch {
      const range = document.createRange();
      range.selectNodeContents(code.current);
      const sel = window.getSelection();
      sel.removeAllRanges();
      sel.addRange(range);
      try {
        ok = document.execCommand("copy");
      } catch {}
    }
    setCopied(ok ? "Copied" : "Selected");
    setTimeout(() => setCopied(""), 1200);
  };
  return html`<div class="cmd-row">
    <span id=${labelId} class="cmd-label" title=${title}>${label}</span>
    ${children}
    <code ref=${code} id=${codeId} class="cmd-code" tabindex="0">${text}</code>
    <span ref=${buttonRef}>
      <${Button} id=${buttonId} class=${copied ? "btn-copy copied" : "btn-copy"} onClick=${copy}>${copied || "Copy"}<//>
    </span>
  </div>`;
}

export function WallpaperView({ active, item, onBack, onPrev, onNext }) {
  const [mode, setMode] = useState("fill");
  const [backend, setBackendPref] = usePref("backend", "swaybg", (v) => backendById(v).id);
  const [env, setEnv] = usePref("env", "niri", (v) => envById(v).id);
  const [color, setColorPref] = usePref("color", "#1e1e2e", normalizeHexColor);
  const [resKey, setResKey] = usePref("res", "screen");
  const [custom, setCustom] = usePref("custom", "1920x1080", parseSize, ({ w, h }) => `${w}x${h}`);
  const [, setWindowSize] = useState("");
  const widthInput = useRef(null);
  const heightInput = useRef(null);
  const copyShell = useRef(null);
  const { bitmap, width, height, error: loadError } = useBitmap(active ? item : null);

  const screenRes = screenResolution();
  const res = resKey === "screen" ? screenRes : resKey === "custom" ? custom : parseSize(resKey);
  const out = { name: "", logicalWidth: res.w, logicalHeight: res.h, scale: 1, bufferWidth: res.w, bufferHeight: res.h };
  const imageW = width ?? item?.dims?.width ?? 0;
  const imageH = height ?? item?.dims?.height ?? 0;
  const b = backendById(backend);
  const fixedColor = b.color === "black";
  const modeInfo = MODES.find((m) => m.id === mode) || MODES[0];
  const cmd = commands({ item, backend, env, mode, color });
  const draw = { bitmap, imageW, imageH, backend, color, out };
  const pills = item
    ? [`Image ${fmtDims(imageW, imageH)}`, item.format?.toUpperCase(), item.size > 0 && formatBytes(item.size), `Output ${res.w}×${res.h}`].filter(Boolean)
    : [];

  const selectMode = (id) => modeSupported(backend, id) && setMode(id);
  const setBackend = (id) => {
    setBackendPref(backendById(id).id);
    if (!modeSupported(id, mode)) setMode("fill");
  };
  const setColor = (raw) => setColorPref(normalizeHexColor(raw));
  const changeCustom = () => {
    const limit = (v, fallback) => Math.max(64, Math.min(16384, Math.round(Number(v) || fallback)));
    setCustom({ w: limit(widthInput.current.value, 1920), h: limit(heightInput.current.value, 1080) });
  };

  useEvent(window, "resize", () => active && setWindowSize(`${window.innerWidth}x${window.innerHeight}`));
  useEvent(window, "keydown", (e) => {
    if (!active || e.ctrlKey || e.metaKey || e.altKey || ["INPUT", "SELECT", "TEXTAREA"].includes(e.target?.tagName)) return;
    const n = Number(e.key);
    if (e.key === "Escape" || e.key === "b") onBack();
    else if (e.key === "ArrowLeft") onPrev();
    else if (e.key === "ArrowRight") onNext();
    else if (e.key === "c") copyShell.current.querySelector("button").click();
    else if (Number.isInteger(n) && n >= 1 && n <= MODES.length) selectMode(MODES[n - 1].id);
  });

  return html`<main id="view-wallpaper" class="view" hidden=${!active}>
    <div class="viewer-bar">
      <${Button} id="btn-wp-back" variant="ghost" title="Back to the image (Esc)" onClick=${onBack}>← Image<//>
      <span id="wp-title" class="wp-title">${item?.name}</span>
    </div>
    <div id="wp-stage" class="wp-stage">
      <${HeroPreview} active=${active && Boolean(item)} modeLabel=${`${modeInfo.label} (${modeInfo.desc})`} draw=${{ ...draw, mode }} />
      <div id="meta-bar" class="meta-bar">${pills.map((text) => html`<span class="meta-pill">${text}</span>`)}</div>
      <div id="warnings-bar" class="warnings-bar">
        ${warnings({ item, loadError, mode, imageW, imageH }, out).map((w) => html`<div class=${w.danger ? "banner banner-danger" : "banner"}>${w.text}</div>`)}
      </div>
    </div>

    <section class="modes-strip" aria-label="Wallpaper modes">
      <div id="modes-grid" class="modes-grid">
        ${MODES.map((m) => html`<${ModeCard} key=${m.id} info=${m} option=${b.modes[m.id]} backendLabel=${b.label}
          selected=${m.id === mode} active=${active && Boolean(item)} draw=${{ ...draw, mode: m.id }} onSelect=${() => selectMode(m.id)} />`)}
      </div>
    </section>

    <section class="controls" aria-label="Output and setter">
      <label class="field" title="Output size the layouts are drawn for (device pixels)">
        <span>Resolution</span>
        <${Select} id="res-select" aria-label="Resolution" value=${resKey} onChange=${setResKey} options=${[
          { value: "screen", label: `This screen · ${screenRes.w}×${screenRes.h}${screenRes.assumed ? " (assumed 1080p)" : ""}` },
          ...PRESETS.map((p) => ({ value: `${p.w}x${p.h}`, label: `${p.w}×${p.h}${p.label ? ` · ${p.label}` : ""}` })),
          { value: "custom", label: "Custom…" },
        ]} />
      </label>
      <div id="res-custom" class="custom-res" hidden=${resKey !== "custom"}>
        <input ref=${widthInput} id="res-w" type="number" min="64" max="16384" aria-label="Width" value=${custom.w} onChange=${changeCustom} />
        <span>×</span>
        <input ref=${heightInput} id="res-h" type="number" min="64" max="16384" aria-label="Height" value=${custom.h} onChange=${changeCustom} />
      </div>
      <label class="field" title="Wallpaper setter (installed ones are never run)">
        <span>Setter</span>
        <${Select} id="backend-select" aria-label="Wallpaper setter" value=${backend} onChange=${setBackend}
          options=${BACKENDS.map((x) => {
            const why = backendIncompatibility(x.id, env);
            return { value: x.id, label: why ? `${x.label} — ${why}` : x.label };
          })} />
      </label>
      <label id="color-control" class=${`color-control field${fixedColor ? " disabled" : ""}`} title=${colorHint(backend)}>
        <span>Colour</span>
        <span class="color-inputs">
          <input id="color-picker" type="color" aria-label="Background color" disabled=${fixedColor} value=${color} onInput=${(e) => setColor(e.target.value)} />
          <input id="color-hex" type="text" maxlength="7" spellcheck=${false} aria-label="Background hex color" disabled=${fixedColor} value=${color} onChange=${(e) => setColor(e.target.value)} />
        </span>
      </label>
    </section>

    <section class="command-panel">
      <${CommandRow} label="Command" codeId="cmd-shell" buttonId="copy-shell" buttonRef=${copyShell} text=${cmd.shell} />
      <${CommandRow} label="Autostart" labelId="config-label" title=${`Autostart / config snippet for ${envById(env).label}`}
        codeId="cmd-config" buttonId="copy-config" text=${cmd.config}>
        <${Select} id="env-select" class="cmd-select" aria-label="Autostart / config environment" title="Where the snippet goes"
          value=${env} onChange=${setEnv} options=${ENVIRONMENTS.map((e) => ({ value: e.id, label: e.label }))} />
      <//>
      <p id="cmd-note" class="cmd-note">
        <span dangerouslySetInnerHTML=${{ __html: cmd.note }}></span>
        ${cmd.extra.map((text) => html`<span class="cmd-note-extra">${` ${text}`}</span>`)}
      </p>
    </section>
  </main>`;
}
