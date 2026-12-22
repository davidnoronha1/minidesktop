// md-bar's page: the same widgets as the user's waybar, in a plain style.
// State arrives from GET /_md/state and as key patches over the aerogel bridge.

import { html, render, useEffect, useState } from "./ui/index.js";
import { batteryIcon, batteryLevel, connect, deviceIcon, lowestBattery, sendAction, state, volumeIcon } from "./common.js";

const openPanel = (panel) => sendAction("panel", { panel });

// Middle uses mousedown because browsers do not fire click for button 1.
function onMiddle(fn) {
  return (e) => {
    if (e.button !== 1) return;
    e.preventDefault();
    fn();
  };
}

function onWheel(fn) {
  return (e) => {
    e.preventDefault();
    fn(e.deltaY < 0 ? 1 : -1);
  };
}

const pad = (n) => String(n).padStart(2, "0");

function calendar(year, month) {
  const first = new Date(year, month, 1);
  const cells = Array(first.getDay()).fill("  ");
  const days = new Date(year, month + 1, 0).getDate();
  for (let d = 1; d <= days; d++) cells.push(String(d).padStart(2));
  const lines = [first.toLocaleDateString("en-GB", { month: "long", year: "numeric" }), "Su Mo Tu We Th Fr Sa"];
  for (let i = 0; i < cells.length; i += 7) lines.push(cells.slice(i, i + 7).join(" "));
  return lines.join("\n");
}

function Clock() {
  const [now, setNow] = useState(() => new Date());
  const [shift, setShift] = useState(0);
  // One timer to the next minute, re-armed by the render it causes.
  useEffect(() => {
    const timer = setTimeout(() => setNow(new Date()), 60005 - (Date.now() % 60000));
    return () => clearTimeout(timer);
  }, [now]);
  const date = now.toLocaleDateString("en-GB", { weekday: "short", day: "2-digit", month: "short" }).replace(",", "");
  return html`<span title=${calendar(now.getFullYear(), now.getMonth() + shift)}
    onWheel=${onWheel((dir) => setShift((s) => s + dir))}
    onMouseLeave=${() => setShift(0)}>${date}  ${pad(now.getHours())}:${pad(now.getMinutes())}</span>`;
}

function Icon({ item }) {
  if (item.icon) return html`<img src=${item.icon} alt="" />`;
  return (item.title || item.app_id || "?")[0].toUpperCase();
}

function Workspaces() {
  return state.workspaces.value?.map((ws) => html`
    <button key=${ws.id} class=${ws.active && "active"}
      onClick=${() => sendAction("workspace", { id: ws.id })}>${ws.idx}</button>`) ?? null;
}

function Taskbar() {
  return state.windows.value?.map(({ id, ...w }) => html`
    <button key=${id} class=${w.focused && "active"} title=${`${w.title}\nLeft: focus · Middle: close · Right: maximize`}
      onClick=${() => sendAction("window-activate", { id })}
      onMouseDown=${onMiddle(() => sendAction("window-close", { id }))}
      onContextMenu=${() => sendAction("window-maximize", { id })}><${Icon} item=${w} /></button>`) ?? null;
}

function Tray() {
  const items = state.tray.value?.filter((item) => item.status !== "Passive") ?? [];
  return items.map((item) => {
    const send = (action, more) => sendAction(action, { id: item.id, ...more });
    return html`<button key=${item.id} title=${item.tooltip || item.title}
      onClick=${() => send("tray-activate")}
      onMouseDown=${onMiddle(() => send("tray-secondary"))}
      onContextMenu=${() => send("tray-menu")}
      onWheel=${onWheel((delta) => send("tray-scroll", { delta }))}><${Icon} item=${item} /></button>`;
  });
}

// A stats panel follows the pointer: it opens after a short rest on its readout and closes
// once the pointer has left both the readout and the panel.
let hoverTimer = 0;
function hoverLater(action, panel, ms) {
  clearTimeout(hoverTimer);
  hoverTimer = setTimeout(() => sendAction(action, { panel }), ms);
}
function hoverEnter(panel) {
  // Collecting the process list takes a moment: start before the panel is asked for.
  sendAction("stats-prefetch");
  hoverLater("panel-show", panel, 60);
}
const hoverLeave = (panel) => hoverLater("panel-hide", panel, 350);
new BroadcastChannel("md-bar-hover").onmessage = ({ data }) =>
  data.inside ? clearTimeout(hoverTimer) : hoverLeave(data.panel);

function Stat({ panel, icon, value }) {
  if (value === null) return null;
  const level = value >= 90 ? "critical" : value >= 75 ? "warning" : "";
  return html`<button class=${`stat ${level}`} onMouseEnter=${() => hoverEnter(panel)}
    onMouseLeave=${() => hoverLeave(panel)}>${icon} <b>${value}%</b></button>`;
}

function System() {
  const system = state.system.value;
  if (!system) return null;
  return html`
    <${Stat} panel="cpu" icon=${"\ue026"} value=${system.cpu} />
    <${Stat} panel="memory" icon=${"\ue021"} value=${system.mem} />
    <${Stat} panel="vram" icon=${"\ue09f"} value=${system.vram} />`;
}

function Bluetooth() {
  const bt = state.bluetooth.value;
  if (!bt) return null;
  const connected = bt.devices.filter((d) => d.connected);
  const title = connected.map((d) => {
    const low = lowestBattery(d);
    return low === null ? d.name : `${d.name}: ${low}%`;
  }).join("\n");
  return html`<button class="bluetooth" title=${title || "Bluetooth"} onClick=${() => openPanel("bluetooth")}>
    ${!bt.powered ? "\ue00b off" : "\ue00b"}
    ${bt.powered && connected.map((d) => {
      const low = lowestBattery(d);
      return html`<span key=${d.mac} class=${low === null ? "device" : `device ${batteryLevel(low)}`}>
        ${deviceIcon(d.icon)}${low === null ? "" : ` ${low}%`}</span>`;
    })}
  </button>`;
}

function Audio() {
  const output = state.audio.value?.outputs.find((d) => d.default) ?? state.audio.value?.outputs[0];
  if (!output) return null;
  return html`<button title="Scroll: volume · Click: sound panel · Right-click: mute"
    onClick=${() => openPanel("audio")}
    onContextMenu=${() => sendAction("audio-mute")}
    onWheel=${onWheel((delta) => sendAction("volume-step", { delta }))}
  >${volumeIcon(output)} ${output.muted ? "muted" : `${output.volume}%`}</button>`;
}

function Backlight() {
  const backlight = state.backlight.value;
  if (!backlight) return null;
  return html`<button title="Scroll: brightness · Click: slider"
    onClick=${() => openPanel("brightness")}
    onWheel=${onWheel((delta) => sendAction("brightness-step", { delta }))}>${"\ue1c3"} ${backlight.percent}%</button>`;
}

function Battery() {
  const [battery, setBattery] = useState(null);
  useEffect(() => {
    navigator.getBattery?.().then((b) => {
      const update = () => setBattery({ percent: Math.round(b.level * 100), charging: b.charging });
      b.addEventListener("levelchange", update);
      b.addEventListener("chargingchange", update);
      update();
    });
  }, []);
  if (!battery) return null;
  const { percent, charging } = battery;
  return html`<button class=${batteryLevel(percent)} title="Battery details"
    onClick=${() => openPanel("battery")}>${batteryIcon(percent, charging)} ${percent}%</button>`;
}

function App() {
  useEffect(() => {
    connect();
    window.addEventListener("mousedown", (e) => e.button === 1 && e.preventDefault());
  }, []);

  return html`
    <nav>
      <button title="Open app launcher" onClick=${() => sendAction("launcher")}>Apps</button>
      <button title="Overview: see and drag all windows" onClick=${() => sendAction("overview")}>${"\ue005"}</button>
      <${Workspaces} />
      <${Taskbar} />
    </nav>
    <${Clock} />
    <nav>
      <${Tray} />
      <${System} />
      <${Bluetooth} />
      <${Audio} />
      <${Backlight} />
      <${Battery} />
      <button title="Lock / Log out / Suspend / Reboot / Shut down" onClick=${() => sendAction("power")}>${"\ue00d"}</button>
    </nav>`;
}

render(html`<${App} />`, document.getElementById("app"));
