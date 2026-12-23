// The contents of the popout panels, rendered inside the bar's page (see popout.js).

import { html, useEffect, useLayoutEffect, useRef, useState } from "./ui/index.js";
import { batteryIcon, batteryLevel, deviceIcon, earbudParts, sendAction, state, volumeIcon } from "./common.js";
import {
  closePanel, contentHeight, leaving, panelEvents, placed, shown, submenuKey, trayItem, unfolded,
  visibleEntries, widthOf,
} from "./popout.js";
import { Stats } from "./stats.js";

/**
 * A range input's value and handlers: it sends while being dragged (at most every 60 ms, plus
 * the final value) and ignores pushed values until the drag is over, so the thumb doesn't
 * jump back.
 */
function useSlider(value, min, max, onChange) {
  const [drag, setDrag] = useState(null);
  const pending = useRef({ timer: 0, value: 0 });
  const send = (v) => {
    pending.current.value = v;
    pending.current.timer ||= setTimeout(() => {
      pending.current.timer = 0;
      onChange(pending.current.value);
    }, 60);
  };
  const at = drag ?? value;
  return [at, {
    type: "range", min, max, value: at,
    onInput: (e) => { const v = Number(e.target.value); setDrag(v); send(v); },
    onChange: () => setTimeout(() => setDrag(null), 400),
    onWheel: (e) => {
      e.preventDefault();
      onChange(Math.min(max, Math.max(min, at + (e.deltaY < 0 ? 5 : -5))));
    },
  }];
}

function Slider({ value, min = 0, max = 100, onChange }) {
  const [at, input] = useSlider(value, min, max, onChange);
  return html`<input ...${input} style=${`--fill: ${((at - min) / (max - min)) * 100}%`} />`;
}

/** PulseAudio's volume scale is cubic in amplitude, so this is what it plays at. */
const decibels = (percent) => 60 * Math.log10(percent / 100);
/** The bottom of the graph; 10% and below sit on it. */
const FLOOR_DB = -60;

/** The volume slider, lying along its own loudness curve. */
function VolumeCurve({ value, max, onChange }) {
  const [at, input] = useSlider(value, 0, max, onChange);
  const top = decibels(max);
  /** 0 at the top of the graph, 1 at the bottom. */
  const depth = (percent) => (top - Math.max(FLOOR_DB, decibels(percent))) / (top - FLOOR_DB);
  const points = [...Array(61).keys()].map((i) => (i * max) / 60);
  const path = (upTo) => [...points.filter((p) => p < upTo), upTo]
    .map((p, i) => `${i ? "L" : "M"}${(p / max) * 100} ${depth(p) * 100}`).join(" ");
  const db = at === 0 ? "-∞" : `${decibels(at) > 0.05 ? "+" : ""}${decibels(at).toFixed(1)}`;
  return html`
    <div class="curve">
      <div class="plot">
        <svg viewBox="0 0 100 100" preserveAspectRatio="none">
          <line class="unity" x1="0" x2="100" y1=${depth(100) * 100} y2=${depth(100) * 100} />
          <path class="rest" d=${path(max)} />
          <path class="done" d=${path(at)} />
        </svg>
        <i style=${`left: ${(at / max) * 100}%; top: ${depth(at) * 100}%`}></i>
      </div>
      <input ...${input} />
    </div>
    <output class="reading">${at}% · ${db} dB</output>`;
}

function Panel({ title, action, children }) {
  return html`
    <header>
      <h1>${title}</h1>
      ${action}
      <button class="close" title="Close (Esc)" onClick=${closePanel}>✕</button>
    </header>
    <main>${children}</main>`;
}

const Empty = ({ children }) => html`<p class="empty">${children}</p>`;

/** Left, right and case side by side; a part the earbuds don't report is shown as absent. */
function Parts({ device }) {
  return html`<li class="parts">${earbudParts(device).map(([label, part]) => html`
    <span key=${label} class=${part ? "part" : "part absent"}>
      <span class="sub">${{ L: "Left", R: "Right" }[label] ?? label}</span>
      ${part
        ? html`<span class=${batteryLevel(part.battery)}>${batteryIcon(part.battery, part.charging)} ${part.battery}%</span>`
        : html`<span>not seen</span>`}
    </span>`)}</li>`;
}

function BluetoothRow({ device, busy }) {
  const { mac, name, icon, paired, connected, battery } = device;
  const working = busy === mac;
  const act = (verb) => sendAction(`bluetooth-${verb}`, { mac });
  const primary = connected ? "disconnect" : paired ? "connect" : "pair";
  return html`
    <li class=${connected && "active"}>
      <span class="glyph">${deviceIcon(icon)}</span>
      <span class="grow">
        <span class="name">${name}</span>
        <span class="sub">
          ${working ? "Working…" : connected ? "Connected" : paired ? "Paired" : "Not paired"}
          ${battery !== null && connected && !device.parts && html` · <span class=${batteryLevel(battery)}>${batteryIcon(battery)} ${battery}%</span>`}
        </span>
      </span>
      ${paired && !connected && html`<button class="quiet" title="Forget this device" disabled=${!!busy}
        onClick=${() => act("remove")}>${"\ue1e6"}</button>`}
      <button class=${!connected && "primary"} disabled=${!!busy} onClick=${() => act(primary)}>
        ${primary[0].toUpperCase() + primary.slice(1)}</button>
    </li>
    ${connected && device.parts && html`<${Parts} device=${device} />`}`;
}

function Bluetooth() {
  const bt = state.bluetooth.value;
  if (bt === undefined) return html`<${Panel} title="Bluetooth" />`;
  if (!bt) return html`<${Panel} title="Bluetooth"><${Empty}>No Bluetooth adapter.<//><//>`;
  const mine = bt.devices.filter((d) => d.paired || d.connected);
  const found = bt.devices.filter((d) => !d.paired && !d.connected);
  const rows = (list) => html`<ul>${list.map((d) => html`<${BluetoothRow} key=${d.mac} device=${d} busy=${bt.busy} />`)}</ul>`;
  const toggle = html`<button role="switch" aria-checked=${bt.powered} class="switch" title="Bluetooth on/off"
    onClick=${() => sendAction("bluetooth-power", { delta: bt.powered ? -1 : 1 })}></button>`;
  return html`
    <${Panel} title="Bluetooth" action=${toggle}>
      ${bt.failure && html`<p class="failure">${bt.failure}</p>`}
      ${!bt.powered ? html`<${Empty}>Bluetooth is off.<//>` : html`
        <h2>My devices</h2>
        ${mine.length ? rows(mine) : html`<${Empty}>None paired yet.<//>`}
        <h2>
          Nearby
          <button disabled=${bt.discovering} onClick=${() => sendAction("bluetooth-scan")}>
            ${bt.discovering ? "Scanning…" : "Scan"}</button>
        </h2>
        ${found.length ? rows(found) : html`<${Empty}>${bt.discovering ? "Looking for devices…" : "Press Scan to find devices."}<//>`}`}
    <//>`;
}

function AudioDevices({ title, direction, devices }) {
  const current = devices.find((d) => d.default) ?? devices[0];
  if (!current) return html`<h2>${title}</h2><${Empty}>No device.<//>`;
  const send = (verb, more) => sendAction(`audio-${verb}`, { direction, name: current.name, ...more });
  const mic = direction === "input";
  return html`
    <h2>
      ${title}
      <button class="mute" title="Mute" aria-pressed=${current.muted} onClick=${() => send("mute")}>
        ${mic ? "\ue04c" : volumeIcon(current)}</button>
    </h2>
    <${VolumeCurve} key=${current.name} value=${current.volume}
      max=${Math.min(160, Math.max(150, current.volume))} onChange=${(v) => send("volume", { delta: v })} />
    <ul>${devices.map((d) => html`
      <li key=${d.name} class=${["choice", d.default && "active"].filter(Boolean).join(" ")}
        onClick=${() => sendAction("audio-default", { direction, name: d.name })}>
        <span class="glyph">${d.default ? "\ue190" : ""}</span>
        <span class="grow name" title=${d.label}>${d.label}</span>
      </li>`)}</ul>`;
}

function Audio() {
  const audio = state.audio.value;
  if (audio === undefined) return html`<${Panel} title="Sound" />`;
  if (!audio) return html`<${Panel} title="Sound"><${Empty}>No audio server.<//><//>`;
  return html`
    <${Panel} title="Sound">
      <${AudioDevices} title="Output" direction="output" devices=${audio.outputs} />
      <${AudioDevices} title="Input" direction="input" devices=${audio.inputs} />
    <//>`;
}

const LEVELS = ["Off", "Low", "Medium", "High"];
const EFFECTS = ["static", "breathing", "cycle", "strobe"];
const COLORS = [0xffffff, 0xff0000, 0xff8000, 0xffff00, 0x00ff00, 0x00ffff, 0x0040ff, 0xa000ff];

function KeyboardBacklight({ keyboard: k }) {
  const effect = Math.max(0, EFFECTS.indexOf(k.effect));
  const set = (mode, color) => sendAction("keyboard-effect", { delta: mode, color });
  return html`
    <h2>Keyboard</h2>
    <div class="segments">${LEVELS.slice(0, k.max + 1).map((name, level) => html`
      <button key=${name} class=${k.level === level && "primary"}
        onClick=${() => sendAction("keyboard-level", { delta: level })}>${name}</button>`)}</div>
    ${k.rgb === "ready" && html`
      <div class="segments">${EFFECTS.map((name, mode) => html`
        <button key=${name} class=${k.effect === name && "primary"}
          onClick=${() => set(mode, k.color)}>${name[0].toUpperCase() + name.slice(1)}</button>`)}</div>
      <div class="swatches">${COLORS.map((color) => {
        const css = `#${color.toString(16).padStart(6, "0")}`;
        return html`<button key=${color} title=${css} aria-pressed=${k.effect !== null && k.color === color}
          style=${`background: ${css}`} onClick=${() => set(effect, color)}></button>`;
      })}</div>`}
    ${k.rgb === "locked" && html`<p class="empty notice">Effects and colour need a one-time permission:
      run <b>sudo make kbd-rules</b> in minidesktop/bar.</p>`}`;
}

function ScreenDetails({ screen: s }) {
  const rows = [
    ["Panel", s.panel],
    ["Mode", s.width && `${s.width}×${s.height} @ ${Math.round(s.hertz)} Hz`],
    ["Size", s.inches && `${s.inches.toFixed(1)}″ · ${Math.round(s.ppi)} ppi`],
    ["Scale", s.scale && `${s.scale}×`],
    ["Variable refresh", s.vrr_supported ? (s.vrr ? "On" : "Off") : null],
    ["Colour area", s.srgb && `${s.srgb}% of sRGB`],
    ["Gamma", s.gamma && s.gamma.toFixed(2)],
    ["Backlight step", s.level === null ? null : `${s.level} of ${s.levels}`],
    ["Driver", s.driver],
  ];
  return html`<h2>Screen</h2>
    <dl>${rows.filter(([, v]) => v).map(([name, v]) => html`<dt>${name}</dt><dd>${v}</dd>`)}</dl>`;
}

function Brightness() {
  const backlight = state.backlight.value;
  const display = state.display.value;
  // Read afresh on each opening, and after the slider moves.
  useEffect(() => {
    const timer = setTimeout(() => sendAction("display-info"), 150);
    return () => clearTimeout(timer);
  }, [backlight?.percent]);
  if (backlight === undefined) return html`<${Panel} title="Display" />`;
  return html`
    <${Panel} title="Display">
      ${backlight ? html`
        <div class="level">
          <span class="glyph">${"\ue1c3"}</span>
          <${Slider} value=${backlight.percent} min=${1}
            onChange=${(v) => sendAction("brightness-set", { delta: v })} />
          <output>${backlight.percent}%</output>
        </div>` : html`<${Empty}>No backlight.<//>`}
      ${display?.screen && html`<${ScreenDetails} screen=${display.screen} />`}
      ${display?.keyboard && html`<${KeyboardBacklight} keyboard=${display.keyboard} />`}
    <//>`;
}

const duration = (minutes) => `${Math.floor(minutes / 60)} h ${String(minutes % 60).padStart(2, "0")} min`;
const fixed = (n, unit, digits = 1) => (n === null ? null : `${n.toFixed(digits)} ${unit}`);

function BatteryDetails({ battery: b }) {
  const charging = b.status === "Charging";
  const rows = [
    [charging ? "Full in" : "Time left", b.minutes === null ? null : duration(b.minutes)],
    [charging ? "Charging at" : "Power draw", b.watts ? fixed(b.watts, "W") : null],
    ["Power adapter", b.plugged_in ? "Plugged in" : "Unplugged"],
    ["Health", b.health === null ? null : `${Math.round(b.health)}% of design`],
    ["Full charge", fixed(b.full_wh, "Wh")],
    ["Design capacity", fixed(b.design_wh, "Wh")],
    ["Voltage", fixed(b.volts, "V", 2)],
    ["Charge limit", b.charge_limit === null ? null : `${b.charge_limit}%`],
    ["Cycles", b.cycles],
    ["Power profile", b.profile],
    ["Model", [b.manufacturer, b.model].filter(Boolean).join(" ") || null],
    ["Technology", b.technology],
  ];
  return html`
    <div class="charge">
      <span class="big ${batteryLevel(b.percent)}">${batteryIcon(b.percent, charging)} ${b.percent}%</span>
      <span class="sub">${b.status}</span>
    </div>
    <div class="meter"><div style=${`width: ${b.percent}%`}></div></div>
    <dl>${rows.filter(([, v]) => v !== null).map(([k, v]) => html`<dt>${k}</dt><dd>${v}</dd>`)}</dl>`;
}

function Battery() {
  const batteries = state.power.value;
  const others = state.bluetooth.value?.devices.filter((d) => d.connected && d.battery !== null) ?? [];
  return html`
    <${Panel} title="Battery">
      ${batteries?.length === 0 && html`<${Empty}>No battery.<//>`}
      ${batteries?.map((b) => html`<${BatteryDetails} key=${b.name} battery=${b} />`)}
      ${others.length > 0 && html`
        <h2>Bluetooth devices</h2>
        <ul>${others.map((d) => html`
          <li key=${d.mac}>
            <span class="glyph">${deviceIcon(d.icon)}</span>
            <span class="grow name">${d.name}</span>
            ${!d.parts && html`<span class=${batteryLevel(d.battery)}>${batteryIcon(d.battery)} ${d.battery}%</span>`}
          </li>
          ${d.parts && html`<${Parts} device=${d} />`}`)}</ul>`}
    <//>`;
}

function MenuRow({ item, entry }) {
  const { id: menu, path, label, depth, enabled, separator, submenu, toggle, checked, icon } = entry;
  if (separator) return html`<hr />`;
  const open = submenu && unfolded.value.has(submenuKey(entry));
  const choose = () => {
    if (!submenu) {
      sendAction("tray-menu-click", { id: item, menu, path });
      return closePanel();
    }
    const next = new Set(unfolded.value);
    if (!next.delete(submenuKey(entry))) next.add(submenuKey(entry));
    unfolded.value = next;
  };
  const mark = !toggle || !checked ? "" : toggle === "radio" ? "\ue191" : "\ue1ef";
  return html`
    <button role="menuitem" class=${toggle === "checkmark" && "check"} disabled=${!enabled}
      aria-checked=${toggle ? checked : undefined} style=${`padding-left: ${8 + depth * 16}px`} onClick=${choose}>
      <span class="glyph">${toggle === "checkmark" ? html`<i class=${checked && "on"}></i>` : icon ? html`<img src=${icon} alt="" />` : mark}</span>
      <span class="grow name">${label}</span>
      ${submenu && html`<span class="arrow">${open ? "▾" : "▸"}</span>`}
    </button>`;
}

/** A tray application's own menu. */
function TrayMenu({ item, menu }) {
  return html`<div class="menu" role="menu">${visibleEntries(menu).map((entry) =>
    html`<${MenuRow} key=${entry.id} item=${item} entry=${entry} />`)}</div>`;
}

const panels = { bluetooth: Bluetooth, audio: Audio, brightness: Brightness, battery: Battery };
// These open while the pointer rests on their readout in the bar.
for (const kind of ["cpu", "memory", "vram"]) panels[kind] = () => html`<${Stats} kind=${kind} />`;

/** The panel's content at its natural height, which the panel around it moves to. */
function Body({ width, children }) {
  const ref = useRef(null);
  useLayoutEffect(() => {
    const measure = () => (contentHeight.value = ref.current.offsetHeight);
    measure();
    const observer = new ResizeObserver(measure);
    observer.observe(ref.current);
    return () => observer.disconnect();
  }, []);
  // Its own width, not the panel's, so nothing reflows while that changes.
  return html`<div ref=${ref} class="body" style=${`width: ${width - 2}px`}>${children}</div>`;
}

export function Popout() {
  const drawn = useRef(null);
  const open = shown.value;
  // Until a tray menu arrives, the panel before it stays.
  if (!open) drawn.current = null;
  else if (!open.name.startsWith("tray:") || trayItem(open.name)?.menu) drawn.current = open;
  const view = drawn.current;
  const item = view && trayItem(view.name);
  const ready = view && (!view.name.startsWith("tray:") || item?.menu);
  const width = ready ? widthOf(view.name) : 0;
  useLayoutEffect(() => {
    if (ready && (placed.peek()?.x !== view.x || placed.peek()?.w !== width)) placed.value = { x: view.x, w: width };
  });
  if (!ready) return null;
  const Shown = panels[view.name];

  const motion = leaving.value ? "leaving" : open.slide ? "entering" : "";
  const height = contentHeight.value;
  // The panel stays and its content is replaced, keyed so that each starts afresh.
  return html`<div class=${`panel ${motion}`} ...${panelEvents}
    style=${`left: ${view.x}px; width: ${width}px; ${height ? `height: ${height + 2}px` : ""}`}>
    <${Body} key=${view.name} width=${width}>
      ${item ? html`<${TrayMenu} item=${item.id} menu=${item.menu} />` : html`<${Shown} />`}
    <//>
  </div>`;
}
