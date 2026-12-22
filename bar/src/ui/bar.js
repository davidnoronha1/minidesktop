// md-bar's page: the same widgets as the user's waybar, in a plain style.
// State arrives from GET /_md/state and as key patches over the aerogel bridge.

import { html, render, useEffect, useState } from "./ui/index.js";
import { batch, signal } from "./ui/signals.js";

const tokenMeta = document.querySelector('meta[name="md-bar-token"]');
const rpcToken = tokenMeta?.getAttribute("content") || "";
tokenMeta?.remove();

// One signal per top-level state key; each module reads only its own signal.
const state = {
  workspaces: signal(null),
  windows: signal(null),
  audio: signal(null),
  backlight: signal(null),
  tray: signal(null),
};
const STATE_KEYS = Object.keys(state);

function assign(key, value) {
  if (key === "workspaces" || key === "windows" || key === "tray") {
    state[key].value = Array.isArray(value) ? value : null;
  } else {
    state[key].value = value ?? null;
  }
}

// A pushed message holds only the keys that changed; a null value hides the module.
function applyState(obj, touched, skipTouched) {
  if (!obj || typeof obj !== "object") return;
  batch(() => {
    for (const key of STATE_KEYS) {
      if (!Object.prototype.hasOwnProperty.call(obj, key)) continue;
      if (touched) {
        if (skipTouched && touched.has(key)) continue;
        touched.add(key);
      }
      assign(key, obj[key]);
    }
  });
}

async function rpc(path, body) {
  const res = await fetch(path, {
    method: body === undefined ? "GET" : "POST",
    headers: { "Content-Type": "application/json", "X-MD-Token": rpcToken },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  if (!res.ok) throw new Error(`HTTP ${res.status}`);
  return (res.headers.get("content-type") || "").includes("application/json") ? res.json() : null;
}

function sendAction(action, fields = {}) {
  rpc("/_md/action", { action, ...fields }).catch(() => {});
}

function decode(data) {
  if (typeof data === "string") return data;
  try {
    if (data instanceof ArrayBuffer) return new TextDecoder().decode(data);
    if (ArrayBuffer.isView(data)) return new TextDecoder().decode(data);
  } catch {}
  return "";
}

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

function Audio() {
  const audio = state.audio.value;
  if (!audio) return null;
  const icon = audio.headphone ? "󰋋" : ["󰕿", "󰖀", "󰕾"][Math.min(2, Math.floor(audio.volume / 33))];
  return html`<button title="Scroll: volume · Click: mute · Right-click: mixer"
    onClick=${() => sendAction("volume-mute")}
    onContextMenu=${() => sendAction("mixer")}
    onWheel=${onWheel((delta) => sendAction("volume-step", { delta }))}
  >${audio.muted ? "󰝟 muted" : `${icon} ${audio.volume}%`}</button>`;
}

function Backlight() {
  const backlight = state.backlight.value;
  if (!backlight) return null;
  return html`<button title="Scroll to change brightness"
    onWheel=${onWheel((delta) => sendAction("brightness-step", { delta }))}>󰃠 ${backlight.percent}%</button>`;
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
  const icon = charging ? "󰂄" : ["󰁺", "󰁼", "󰁾", "󰂀", "󰁹"][Math.min(4, Math.floor(percent / 20))];
  const level = percent <= 10 ? "critical" : percent <= 25 ? "warning" : "";
  return html`<span class=${level}>${icon} ${percent}%</span>`;
}

function App() {
  useEffect(() => {
    const touched = new Set();
    window.aerogel?.onMessage?.("md-bar", (data) => applyState(JSON.parse(decode(data)), touched, false));
    // Keys already pushed are newer than this snapshot, so they are skipped.
    rpc("/_md/state").then((full) => applyState(full, touched, true)).catch(() => {});
    window.addEventListener("contextmenu", (e) => e.preventDefault());
    window.addEventListener("dragstart", (e) => e.preventDefault());
    window.addEventListener("mousedown", (e) => e.button === 1 && e.preventDefault());
  }, []);

  return html`
    <nav>
      <button title="Open app launcher" onClick=${() => sendAction("launcher")}>Apps</button>
      <button title="Overview: see and drag all windows" onClick=${() => sendAction("overview")}>󰕰</button>
      <${Workspaces} />
      <${Taskbar} />
    </nav>
    <${Clock} />
    <nav>
      <${Tray} />
      <${Audio} />
      <${Backlight} />
      <${Battery} />
      <button title="Lock / Log out / Suspend / Reboot / Shut down" onClick=${() => sendAction("power")}>⏻</button>
    </nav>`;
}

render(html`<${App} />`, document.getElementById("app"));
