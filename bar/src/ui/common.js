// What the bar and its panels share: the state pushed by md-bar, and the calls back to it.

import { batch, signal } from "./ui/signals.js";

const tokenMeta = document.querySelector('meta[name="md-bar-token"]');
const rpcToken = tokenMeta?.getAttribute("content") || "";
tokenMeta?.remove();

// One signal per top-level state key; each component reads only its own signal. A value is
// undefined until the first answer arrives, and null when md-bar has nothing to report.
export const state = {
  workspaces: signal(undefined),
  windows: signal(undefined),
  audio: signal(undefined),
  backlight: signal(undefined),
  bluetooth: signal(undefined),
  keyboard: signal(undefined),
  power: signal(undefined),
  usage: signal(undefined),
  activity: signal(undefined),
  tray: signal(undefined),
};

// A pushed message holds only the keys that changed; a null value hides the module.
function applyState(obj, touched, skipTouched) {
  if (!obj || typeof obj !== "object") return;
  batch(() => {
    for (const [key, target] of Object.entries(state)) {
      if (!Object.hasOwn(obj, key)) continue;
      if (skipTouched && touched.has(key)) continue;
      touched.add(key);
      target.value = obj[key] ?? null;
    }
  });
}

export async function rpc(path, body) {
  const res = await fetch(path, {
    method: body === undefined ? "GET" : "POST",
    headers: { "Content-Type": "application/json", "X-MD-Token": rpcToken },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  if (!res.ok) throw new Error(`HTTP ${res.status}`);
  return (res.headers.get("content-type") || "").includes("application/json") ? res.json() : null;
}

export function sendAction(action, fields = {}) {
  return rpc("/_md/action", { action, ...fields }).catch(() => {});
}

/** Change something about the computer: one of the commands in sysinfo.zig. The change comes
    back as new state. */
export const command = (name, value = {}) => sendAction("system", { command: { [name]: value } });

export function connect() {
  const touched = new Set();
  window.aerogel?.onMessage?.("md-bar", (data) => {
    const text = typeof data === "string" ? data : new TextDecoder().decode(data);
    applyState(JSON.parse(text), touched, false);
  });
  // Keys already pushed are newer than this snapshot, so they are skipped.
  rpc("/_md/state").then((full) => applyState(full, touched, true)).catch(() => {});
  window.addEventListener("contextmenu", (e) => e.preventDefault());
  window.addEventListener("dragstart", (e) => e.preventDefault());
}

// Icons are Siji glyphs.
export function batteryIcon(percent, charging) {
  return charging ? "\ue23a" : ["\ue242", "\ue244", "\ue246", "\ue248", "\ue24a"][Math.min(4, Math.floor(percent / 20))];
}

/** Several batteries as one, each counting for its capacity; null without any. */
export function wholeBattery(batteries) {
  const known = batteries?.filter((b) => b.percent !== null) ?? [];
  if (!known.length) return null;
  const size = (b) => (known.every((k) => k.full_wh) ? b.full_wh : 1);
  const total = known.reduce((sum, b) => sum + size(b), 0);
  return {
    percent: Math.round(known.reduce((sum, b) => sum + b.percent * size(b), 0) / total),
    charging: known.some((b) => b.status === "Charging"),
  };
}

/** Up to four levels of a keyboard's light as [name, level]; some keyboards have hundreds. */
export function keyboardLevels(max) {
  if (max === 1) return [["Off", 0], ["On", 1]];
  const names = ["Off", "Low", "Medium", "High"].slice(0, max + 1);
  return names.map((name, i) => [name, max > 3 ? Math.round((max * i) / 3) : i]);
}

export const batteryLevel = (percent) => (percent <= 10 ? "critical" : percent <= 25 ? "warning" : "");

/** Earbud parts as [label, part or null], or null for devices that don't report them. */
export function earbudParts(device) {
  const parts = device.parts;
  return parts && [["L", parts.left], ["R", parts.right], ["Case", parts.case]];
}

/** The one figure for a connected device: the emptier earbud if known, else what BlueZ has. */
export function lowestBattery(device) {
  const buds = [device.parts?.left, device.parts?.right].filter(Boolean).map((part) => part.battery);
  return buds.length ? Math.min(...buds) : device.battery;
}

export function volumeIcon(device) {
  if (device.muted) return "\ue202";
  return device.headphone ? "\ue04d" : ["\ue204", "\ue050", "\ue203"][Math.min(2, Math.floor(device.volume / 33))];
}

export function deviceIcon(icon) {
  if (icon.startsWith("audio")) return "\ue04d";
  if (icon === "input-gaming") return "\ue19d";
  if (icon === "computer") return "\ue1d8";
  return "\ue00b";
}
