// md-bar's page: a Preact rendering of ~/.config/waybar/config.jsonc + style.css.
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

function onLeft(fn) {
  return (e) => {
    if (e.button === 0) fn(e);
  };
}

// Middle uses mousedown because browsers do not fire click for button 1.
function onMiddle(fn) {
  return (e) => {
    if (e.button !== 1) return;
    e.preventDefault();
    fn();
  };
}

function onRight(fn) {
  return (e) => {
    e.preventDefault();
    e.stopPropagation();
    fn();
  };
}

function onWheel(fn) {
  return (e) => {
    e.preventDefault();
    fn(e.deltaY < 0 ? 1 : -1);
  };
}

const WEEKDAYS = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
const MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
const MONTH_NAMES = [
  "January", "February", "March", "April", "May", "June",
  "July", "August", "September", "October", "November", "December",
];

const FIRST_WEEKDAY = (() => {
  try {
    const info = new Intl.Locale(navigator.language || "en-US").getWeekInfo?.();
    if (info) return info.firstDay % 7; // 1..7 (Mon..Sun) -> JS 0..6 (Sun..Sat)
  } catch {}
  return 0;
})();

function formatClock(d) {
  const dd = String(d.getDate()).padStart(2, "0");
  const hh = String(d.getHours()).padStart(2, "0");
  const mm = String(d.getMinutes()).padStart(2, "0");
  return `${WEEKDAYS[d.getDay()]} ${dd} ${MONTHS[d.getMonth()]}  ${hh}:${mm}`;
}

function monthCalendar(year, month) {
  const width = 20;
  const title = `${MONTH_NAMES[month]} ${year}`;
  const pad = Math.max(0, Math.floor((width - title.length) / 2));
  const weekdays = [];
  for (let i = 0; i < 7; i++) weekdays.push(WEEKDAYS[(FIRST_WEEKDAY + i) % 7].slice(0, 2));
  const lines = [" ".repeat(pad) + title, weekdays.join(" ")];

  const first = new Date(year, month, 1);
  const days = new Date(year, month + 1, 0).getDate();
  const start = (first.getDay() - FIRST_WEEKDAY + 7) % 7;
  const cells = Array(start).fill("");
  for (let d = 1; d <= days; d++) cells.push(String(d));
  while (cells.length % 7 !== 0) cells.push("");
  for (let i = 0; i < cells.length; i += 7) {
    lines.push(cells.slice(i, i + 7).map((c) => c.padStart(2, " ")).join(" ").trimEnd());
  }
  return lines.join("\n");
}

const AUDIO_ICONS = ["󰕿", "󰖀", "󰕾"];
const BATTERY_ICONS = ["󰁺", "󰁼", "󰁾", "󰂀", "󰁹"];

function audioText(audio) {
  if (audio.muted) return "󰝟 muted";
  if (audio.headphone) return `󰋋 ${audio.volume}%`;
  const i = Math.max(0, Math.min(AUDIO_ICONS.length - 1, Math.floor(audio.volume / 33)));
  return `${AUDIO_ICONS[i]} ${audio.volume}%`;
}

function batteryIcon(percent) {
  const i = Math.max(0, Math.min(BATTERY_ICONS.length - 1, Math.floor(percent / 20)));
  return BATTERY_ICONS[i];
}

function firstLetter(item) {
  const s = item?.title || item?.app_id || "";
  return (s.trim()[0] || "?").toUpperCase();
}

function IconOrLetter({ icon, item }) {
  if (icon) return html`<img src=${icon} alt="" draggable=${false} />`;
  return html`<span class="fallback">${firstLetter(item)}</span>`;
}

function Workspaces() {
  const list = state.workspaces.value;
  if (!list?.length) return null;
  return html`
    <div id="workspaces">
      ${list.map((ws) => html`
        <button
          key=${ws.id}
          type="button"
          class=${ws.active ? "active" : ""}
          onClick=${onLeft(() => sendAction("workspace", { id: ws.id }))}
        >${ws.idx}</button>`)}
    </div>`;
}

function Taskbar() {
  const list = state.windows.value;
  if (!list?.length) return null;
  return html`
    <div id="taskbar">
      ${list.map((w) => html`
        <button
          key=${w.id}
          type="button"
          class=${w.focused ? "active" : ""}
          title=${`${w.title || ""}\nLeft: focus · Middle: close · Right: maximize`}
          onClick=${onLeft(() => sendAction("window-activate", { id: w.id }))}
          onMouseDown=${onMiddle(() => sendAction("window-close", { id: w.id }))}
          onContextMenu=${onRight(() => sendAction("window-maximize", { id: w.id }))}
        ><${IconOrLetter} icon=${w.icon} item=${w} /></button>`)}
    </div>`;
}

function Tray() {
  const list = state.tray.value;
  const visible = list?.filter((item) => item.status !== "Passive") || [];
  if (!visible.length) return null;
  return html`
    <div id="tray" class="module">
      ${visible.map((item) => html`
        <button
          key=${item.id}
          type="button"
          class="tray-item"
          title=${item.tooltip || item.title || ""}
          onClick=${onLeft(() => sendAction("tray-activate", { id: item.id }))}
          onMouseDown=${onMiddle(() => sendAction("tray-secondary", { id: item.id }))}
          onContextMenu=${onRight(() => sendAction("tray-menu", { id: item.id }))}
          onWheel=${onWheel((delta) => sendAction("tray-scroll", { id: item.id, delta }))}
        ><${IconOrLetter} icon=${item.icon} item=${item} /></button>`)}
    </div>`;
}

function Clock() {
  const [now, setNow] = useState(() => new Date());
  const [shift, setShift] = useState(0);

  useEffect(() => {
    let alive = true;
    let timer = 0;
    const arm = () => {
      const d = new Date();
      const delay = 60000 - (d.getTime() % 60000) + 5;
      timer = setTimeout(() => {
        if (!alive) return;
        setNow(new Date());
        arm();
      }, delay);
    };
    arm();
    return () => {
      alive = false;
      clearTimeout(timer);
    };
  }, []);

  const view = new Date(now.getFullYear(), now.getMonth() + shift, 1);
  return html`
    <div
      id="clock"
      class="module"
      title=${monthCalendar(view.getFullYear(), view.getMonth())}
      onWheel=${onWheel((dir) => setShift((s) => s + dir))}
      onMouseLeave=${() => setShift(0)}
    >${formatClock(now)}</div>`;
}

function Audio() {
  const audio = state.audio.value;
  if (!audio) return null;
  return html`
    <div
      id="pulseaudio"
      class="module"
      title="Scroll: volume · Click: mute · Right-click: mixer"
      onClick=${onLeft(() => sendAction("volume-mute"))}
      onContextMenu=${onRight(() => sendAction("mixer"))}
      onWheel=${onWheel((delta) => sendAction("volume-step", { delta }))}
    >${audioText(audio)}</div>`;
}

function Backlight() {
  const backlight = state.backlight.value;
  if (!backlight) return null;
  return html`
    <div
      id="backlight"
      class="module"
      title="Scroll to change brightness"
      onWheel=${onWheel((delta) => sendAction("brightness-step", { delta }))}
    >${`󰃠 ${backlight.percent}%`}</div>`;
}

function Battery() {
  const [battery, setBattery] = useState(null);

  useEffect(() => {
    let alive = true;
    let b = null;
    const update = () => {
      if (alive && b) {
        setBattery({
          percent: Math.round(b.level * 100),
          charging: Boolean(b.charging),
        });
      }
    };
    if (!navigator.getBattery) return undefined;
    navigator.getBattery().then((x) => {
      if (!alive) return;
      b = x;
      update();
      x.addEventListener("levelchange", update);
      x.addEventListener("chargingchange", update);
    }).catch(() => {});
    return () => {
      alive = false;
      if (b) {
        b.removeEventListener("levelchange", update);
        b.removeEventListener("chargingchange", update);
      }
    };
  }, []);

  if (!battery) return null;
  const { percent, charging } = battery;
  let cls = "module";
  if (percent <= 10) cls += " critical";
  else if (percent <= 25) cls += " warning";
  const text = charging ? `󰂄 ${percent}%` : `${batteryIcon(percent)} ${percent}%`;
  return html`<div id="battery" class=${cls}>${text}</div>`;
}

function App() {
  useEffect(() => {
    let alive = true;
    const touched = new Set();
    const onMessage = (data) => {
      let patch;
      try {
        patch = JSON.parse(decode(data));
      } catch {
        return;
      }
      applyState(patch, touched, false);
    };
    const off = window.aerogel?.onMessage?.("md-bar", onMessage);
    rpc("/_md/state").then((full) => {
      if (alive) applyState(full, touched, true);
    }).catch(() => {});

    const stopMenu = (e) => e.preventDefault();
    const stopDrag = (e) => e.preventDefault();
    const stopMiddle = (e) => {
      if (e.button === 1) e.preventDefault();
    };
    window.addEventListener("contextmenu", stopMenu);
    window.addEventListener("dragstart", stopDrag);
    window.addEventListener("mousedown", stopMiddle);
    return () => {
      alive = false;
      if (typeof off === "function") off();
      window.removeEventListener("contextmenu", stopMenu);
      window.removeEventListener("dragstart", stopDrag);
      window.removeEventListener("mousedown", stopMiddle);
    };
  }, []);

  return html`
    <div id="bar">
      <div class="box left">
        <div
          id="custom-launcher"
          class="module"
          title="Open app launcher"
          onClick=${onLeft(() => sendAction("launcher"))}
        >  Apps</div>
        <div
          id="custom-overview"
          class="module"
          title="Overview: see and drag all windows"
          onClick=${onLeft(() => sendAction("overview"))}
        >󰕰</div>
        <${Workspaces} />
        <${Taskbar} />
      </div>
      <div class="box center">
        <${Clock} />
      </div>
      <div class="box right">
        <${Tray} />
        <${Audio} />
        <${Backlight} />
        <${Battery} />
        <div
          id="custom-power"
          class="module"
          title="Lock / Log out / Suspend / Reboot / Shut down"
          onClick=${onLeft(() => sendAction("power"))}
        >⏻</div>
      </div>
    </div>`;
}

render(html`<${App} />`, document.getElementById("app"));
