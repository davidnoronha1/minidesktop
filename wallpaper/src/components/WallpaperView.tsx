// Wallpaper panel: shows how the current image lands in each layout mode for a chosen resolution
// and setter, and prints the command and autostart line.

import { Button, cx, Select, useEvent } from "@aerogel/ui";
import { useLayoutEffect, useRef, useState } from "preact/hooks";
import { MODES, normalizeHexColor } from "/swaybg-math.js";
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
  placement,
  renderOps,
} from "/backends.js";
import { formatBytes } from "/imageinfo.js";
import { screenResolution } from "/screen.js";
import { decodeBitmap } from "/tiff.js";
import { View, ViewBar } from "./View";
import styles from "./WallpaperView.module.css";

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

function fitFrame(frame: HTMLElement, canvas: HTMLCanvasElement, maxW: number, maxH: number, bw: number, bh: number) {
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

const fmtDims = (w: number, h: number) => (w > 0 && h > 0 ? `${w}×${h}` : "—");

function warnings({ item, loadError, mode, imageW, imageH }: any, { w: bw, h: bh }: any) {
  if (!item) return [];
  if (loadError) {
    return [{ danger: true, text: `The browser cannot decode this image (${loadError}), so no preview is shown.` }];
  }
  if (mode === "solid_color" || !(imageW > 0)) return [];
  if (mode === "fill" || mode === "stretch" || mode === "fit") {
    const upX = bw / imageW;
    const upY = bh / imageH;
    const maxUp = mode === "fit" ? Math.min(upX, upY) : Math.max(upX, upY);
    if (maxUp >= 1.35) {
      return [
        {
          text: `Image (${imageW}×${imageH}) is smaller than the output (${bw}×${bh}), ~${maxUp.toFixed(1)}× upscale may look blurry in ${mode} mode.`,
        },
      ];
    }
  } else if (mode === "center" && (imageW > bw || imageH > bh)) {
    return [{ text: "Center: the image is larger than the output and will be cropped equally on each edge." }];
  }
  return [];
}

function commands({ item, backend, env, mode, color }: any) {
  if (!item) return { shell: "", config: "", note: "", extra: [] as string[] };
  const b = backendById(backend);
  const opts = { imagePath: item.path, mode, color };
  const snip = formatSnippet(env, backend, opts);
  const extra = [
    `Assumed path: ${item.path}. Images from a folder or opened by hand are assumed to live in ~/Pictures, so copy the file there or edit the path.`,
  ];
  const why = backendIncompatibility(backend, env);
  if (why) extra.push(`${b.label}: ${why}.`);
  if (!b.perOutput) extra.push(`${b.label} sets every monitor; the commands here omit the output name.`);
  if (snip.note) extra.push(snip.note.trim());
  return { shell: formatCommand(backend, opts), config: snip.text, note: applyNote(backend, mode), extra };
}

function usePref<T>(name: string, fallback: any, parse: (v: string) => T = (v) => v as unknown as T, format = (v: T) => String(v)) {
  const [value, setValue] = useState<T>(() => {
    let stored: string | null = null;
    try {
      stored = localStorage.getItem(PREFS + name);
    } catch {}
    return parse(stored ?? fallback);
  });
  const store = (next: T) => {
    setValue(next);
    try {
      localStorage.setItem(PREFS + name, format(next));
    } catch {}
  };
  return [value, store] as const;
}

const parseSize = (text: string) => {
  const [w, h] = text.split("x").map(Number);
  return { w: w || 1920, h: h || 1080 };
};

function useBitmap(item: any) {
  const [decoded, setDecoded] = useState<any>({ item: null, bitmap: null, error: null });
  useLayoutEffect(() => {
    if (!item) return undefined;
    let live = true;
    let bitmap: ImageBitmap | null = null;
    (async () => {
      try {
        const image = await decodeBitmap(item);
        bitmap = image.bitmap;
        if (live) setDecoded({ item, ...image, error: null });
        else bitmap?.close();
      } catch (err: any) {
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

function useLayoutPreview(ref: any, active: boolean, size: any, { bitmap, imageW, imageH, backend, mode, color, res }: any) {
  useLayoutEffect(() => {
    if (!active || !ref.current) return;
    const { maxW, maxH, frame, canvas } = size(ref.current);
    fitFrame(frame, canvas, maxW, maxH, res.w, res.h);
    const pl = placement(backend, mode, imageW, imageH, res.w, res.h, color);
    renderOps(canvas, bitmap, pl, res.w, res.h, imageW);
  });
}

function HeroPreview({ active, modeLabel, draw }: any) {
  const root = useRef<HTMLDivElement>(null);
  useLayoutPreview(
    root,
    active,
    (el: HTMLElement) => ({
      maxW: Math.max(240, Math.min((el.parentNode as HTMLElement).clientWidth - 40, 820)),
      maxH: Math.max(150, Math.min(window.innerHeight * 0.4, 420)),
      frame: el.querySelector("[data-frame]"),
      canvas: el.querySelector("canvas"),
    }),
    draw,
  );
  return (
    <div class={styles.hero} ref={root}>
      <div id="hero-frame" class={styles.monitor} data-frame>
        <canvas id="hero-canvas" />
      </div>
      <div class={styles.heroCaption}>
        <span id="hero-mode-label">{modeLabel}</span>
        <span id="hero-output-label" class={styles.muted}>{`${draw.res.w}×${draw.res.h} output`}</span>
      </div>
    </div>
  );
}

function ModeCard({ info, option, backendLabel, selected, active, draw, onSelect }: any) {
  const root = useRef<HTMLButtonElement>(null);
  useLayoutPreview(
    root,
    active,
    (card: HTMLElement) => ({
      maxW: Math.max(80, card.clientWidth - 16),
      maxH: 90,
      frame: card.querySelector("[data-frame]"),
      canvas: card.querySelector("canvas"),
    }),
    draw,
  );
  return (
    <button
      ref={root}
      type="button"
      data-mode={info.id}
      disabled={!option}
      class={cx(styles.mode, selected && styles.active)}
      aria-pressed={selected}
      title={
        option
          ? `${info.label}: ${info.desc} — ${backendLabel} ${option}`
          : `${backendLabel} has no ${info.label.toLowerCase()} mode`
      }
      onClick={onSelect}
    >
      <div class={styles.modeFrame} data-frame>
        <canvas />
      </div>
      <div class={styles.modeName}>{info.label}</div>
      <div class={styles.modeOption}>{option || `not in ${backendLabel}`}</div>
    </button>
  );
}

function CommandRow({ label, labelId, title, codeId, buttonId, buttonRef, text, children }: any) {
  const code = useRef<HTMLElement>(null);
  const [copied, setCopied] = useState("");
  const copy = async () => {
    let ok = false;
    try {
      await navigator.clipboard.writeText(code.current?.textContent || "");
      ok = true;
    } catch {
      const range = document.createRange();
      range.selectNodeContents(code.current!);
      const sel = window.getSelection()!;
      sel.removeAllRanges();
      sel.addRange(range);
      try {
        ok = document.execCommand("copy");
      } catch {}
    }
    setCopied(ok ? "Copied" : "Selected");
    setTimeout(() => setCopied(""), 1200);
  };
  return (
    <div class={styles.commandRow}>
      <span id={labelId} class={styles.commandLabel} title={title}>
        {label}
      </span>
      {children}
      <code ref={code} id={codeId} class={styles.commandCode} tabIndex={0}>
        {text}
      </code>
      <span ref={buttonRef}>
        <Button id={buttonId} class={cx(styles.copy, copied && styles.copied)} onClick={copy}>
          {copied || "Copy"}
        </Button>
      </span>
    </div>
  );
}

export function WallpaperView({ active, item, onBack, onPrev, onNext }: any) {
  const [mode, setMode] = useState("fill");
  const [backend, setBackendPref] = usePref<string>("backend", "swaybg", (v) => backendById(v).id);
  const [env, setEnv] = usePref<string>("env", "niri", (v) => envById(v).id);
  const [color, setColorPref] = usePref<string>("color", "#1e1e2e", normalizeHexColor);
  const [resKey, setResKey] = usePref<string>("res", "screen");
  const [custom, setCustom] = usePref("custom", "1920x1080", parseSize, ({ w, h }) => `${w}x${h}`);
  const [, setWindowSize] = useState("");
  const widthInput = useRef<HTMLInputElement>(null);
  const heightInput = useRef<HTMLInputElement>(null);
  const copyShell = useRef<HTMLSpanElement>(null);
  const { bitmap, width, height, error: loadError } = useBitmap(active ? item : null);

  const screenRes = screenResolution();
  const res = resKey === "screen" ? screenRes : resKey === "custom" ? custom : parseSize(resKey);
  const imageW = width ?? item?.dims?.width ?? 0;
  const imageH = height ?? item?.dims?.height ?? 0;
  const b = backendById(backend);
  const fixedColor = b.color === "black";
  const modeInfo = MODES.find((m: any) => m.id === mode) || MODES[0];
  const cmd = commands({ item, backend, env, mode, color });
  const draw = { bitmap, imageW, imageH, backend, color, res };
  const pills = item
    ? [
        `Image ${fmtDims(imageW, imageH)}`,
        item.format?.toUpperCase(),
        item.size > 0 && formatBytes(item.size),
        `Output ${res.w}×${res.h}`,
      ].filter(Boolean)
    : [];

  const selectMode = (id: string) => b.modes[id] && setMode(id);
  const setBackend = (id: string) => {
    setBackendPref(backendById(id).id);
    if (!backendById(id).modes[mode]) setMode("fill");
  };
  const setColor = (raw: string) => setColorPref(normalizeHexColor(raw));
  const changeCustom = () => {
    const limit = (v: any, fallback: number) => Math.max(64, Math.min(16384, Math.round(Number(v) || fallback)));
    setCustom({
      w: limit(widthInput.current?.value, 1920),
      h: limit(heightInput.current?.value, 1080),
    });
  };

  useEvent(window, "resize", () => active && setWindowSize(`${window.innerWidth}x${window.innerHeight}`));
  useEvent(window, "keydown", (e: KeyboardEvent) => {
    if (
      !active ||
      e.ctrlKey ||
      e.metaKey ||
      e.altKey ||
      ["INPUT", "SELECT", "TEXTAREA"].includes((e.target as HTMLElement)?.tagName)
    )
      return;
    const n = Number(e.key);
    if (e.key === "Escape" || e.key === "b") onBack();
    else if (e.key === "ArrowLeft") onPrev();
    else if (e.key === "ArrowRight") onNext();
    else if (e.key === "c") copyShell.current?.querySelector("button")?.click();
    else if (Number.isInteger(n) && n >= 1 && n <= MODES.length) selectMode(MODES[n - 1].id);
  });

  return (
    <View id="view-wallpaper" class={styles.view} active={active}>
      <ViewBar>
        <Button id="btn-wp-back" variant="ghost" title="Back to the image (Esc)" onClick={onBack}>
          ← Image
        </Button>
        <span id="wp-title" class={styles.title}>
          {item?.name}
        </span>
      </ViewBar>
      <div id="wp-stage" class={styles.stage}>
        <HeroPreview
          active={active && Boolean(item)}
          modeLabel={`${modeInfo.label} (${modeInfo.desc})`}
          draw={{ ...draw, mode }}
        />
        <div id="meta-bar" class={styles.pills}>
          {pills.map((text) => (
            <span class={styles.pill}>{text}</span>
          ))}
        </div>
        <div id="warnings-bar" class={styles.warnings}>
          {warnings({ item, loadError, mode, imageW, imageH }, res).map((w) => (
            <div class={cx(styles.banner, w.danger && styles.bannerDanger)}>{w.text}</div>
          ))}
        </div>
      </div>

      <section class={styles.modes} aria-label="Wallpaper modes">
        <div id="modes-grid" class={styles.modesGrid}>
          {MODES.map((m: any) => (
            <ModeCard
              key={m.id}
              info={m}
              option={b.modes[m.id]}
              backendLabel={b.label}
              selected={m.id === mode}
              active={active && Boolean(item)}
              draw={{ ...draw, mode: m.id }}
              onSelect={() => selectMode(m.id)}
            />
          ))}
        </div>
      </section>

      <section class={styles.controls} aria-label="Output and setter">
        <label class={styles.field} title="Output size the layouts are drawn for (device pixels)">
          <span>Resolution</span>
          <Select
            id="res-select"
            aria-label="Resolution"
            value={resKey}
            onChange={setResKey}
            options={[
              {
                value: "screen",
                label: `This screen · ${screenRes.w}×${screenRes.h}${screenRes.assumed ? " (assumed 1080p)" : ""}`,
              },
              ...PRESETS.map((p) => ({ value: `${p.w}x${p.h}`, label: `${p.w}×${p.h}${p.label ? ` · ${p.label}` : ""}` })),
              { value: "custom", label: "Custom…" },
            ]}
          />
        </label>
        <div id="res-custom" class={styles.customSize} hidden={resKey !== "custom"}>
          <input
            // onChangeCapture: preact/compat would turn onChange into onInput.
            ref={widthInput}
            id="res-w"
            type="number"
            min="64"
            max="16384"
            aria-label="Width"
            value={custom.w}
            onChangeCapture={changeCustom}
          />
          <span>×</span>
          <input
            ref={heightInput}
            id="res-h"
            type="number"
            min="64"
            max="16384"
            aria-label="Height"
            value={custom.h}
            onChangeCapture={changeCustom}
          />
        </div>
        <label class={styles.field} title="Wallpaper setter (installed ones are never run)">
          <span>Setter</span>
          <Select
            id="backend-select"
            aria-label="Wallpaper setter"
            value={backend}
            onChange={setBackend}
            options={BACKENDS.map((x: any) => {
              const why = backendIncompatibility(x.id, env);
              return { value: x.id, label: why ? `${x.label} — ${why}` : x.label };
            })}
          />
        </label>
        <label
          id="color-control"
          class={cx(styles.color, styles.field, fixedColor && styles.disabled)}
          title={colorHint(backend)}
        >
          <span>Colour</span>
          <span class={styles.colorInputs}>
            <input
              id="color-picker"
              type="color"
              aria-label="Background color"
              disabled={fixedColor}
              value={color}
              onInput={(e) => setColor(e.currentTarget.value)}
            />
            <input
              id="color-hex"
              type="text"
              maxLength={7}
              spellcheck={false}
              aria-label="Background hex color"
              disabled={fixedColor}
              value={color}
              onChangeCapture={(e) => setColor(e.currentTarget.value)}
            />
          </span>
        </label>
      </section>

      <section class={styles.commands}>
        <CommandRow label="Command" codeId="cmd-shell" buttonId="copy-shell" buttonRef={copyShell} text={cmd.shell} />
        <CommandRow
          label="Autostart"
          labelId="config-label"
          title={`Autostart / config snippet for ${envById(env).label}`}
          codeId="cmd-config"
          buttonId="copy-config"
          text={cmd.config}
        >
          <Select
            id="env-select"
            class={styles.commandSelect}
            aria-label="Autostart / config environment"
            title="Where the snippet goes"
            value={env}
            onChange={setEnv}
            options={ENVIRONMENTS.map((e: any) => ({ value: e.id, label: e.label }))}
          />
        </CommandRow>
        <p id="cmd-note" class={styles.commandNote}>
          <span dangerouslySetInnerHTML={{ __html: cmd.note }} />
          {cmd.extra.map((text: string) => (
            <span class={styles.commandNoteExtra}>{` ${text}`}</span>
          ))}
        </p>
      </section>
    </View>
  );
}
