// What the bar and its panels share: the state pushed by md-bar, and the calls back to it.

import { batch, signal } from "@aerogel/ui/signals";

const tokenMeta = document.querySelector('meta[name="md-bar-token"]');
const rpcToken = tokenMeta?.getAttribute("content") || "";
tokenMeta?.remove();

// One signal per top-level state key; each component reads only its own signal. A value is
// undefined until the first answer arrives, and null when md-bar has nothing to report.
export const state = {
  workspaces: signal<any>(undefined),
  windows: signal<any>(undefined),
  audio: signal<any>(undefined),
  backlight: signal<any>(undefined),
  bluetooth: signal<any>(undefined),
  keyboard: signal<any>(undefined),
  power: signal<any>(undefined),
  usage: signal<any>(undefined),
  activity: signal<any>(undefined),
  tray: signal<any>(undefined),
};

function applyState(obj: any, touched: Set<string>, skipTouched: boolean) {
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

async function rpc(path: string, body?: unknown) {
  const res = await fetch(path, {
    method: body === undefined ? "GET" : "POST",
    headers: { "Content-Type": "application/json", "X-MD-Token": rpcToken },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  if (!res.ok) throw new Error(`HTTP ${res.status}`);
  return (res.headers.get("content-type") || "").includes("application/json") ? res.json() : null;
}

export function sendAction(action: string, fields: Record<string, unknown> = {}) {
  return rpc("/_md/action", { action, ...fields }).catch(() => {});
}

export const command = (name: string, value: unknown = {}) => sendAction("system", { command: { [name]: value } });

export function connect() {
  const touched = new Set<string>();
  (window as any).aerogel?.onMessage?.("md-bar", (data: string | ArrayBuffer) => {
    const text = typeof data === "string" ? data : new TextDecoder().decode(data);
    applyState(JSON.parse(text), touched, false);
  });
  rpc("/_md/state").then((full) => applyState(full, touched, true)).catch(() => {});
  window.addEventListener("contextmenu", (e) => e.preventDefault());
  window.addEventListener("dragstart", (e) => e.preventDefault());
}

export function batteryIcon(percent: number, charging = false) {
  return charging ? "\ue23a" : ["\ue242", "\ue244", "\ue246", "\ue248", "\ue24a"][Math.min(4, Math.floor(percent / 20))];
}

export function wholeBattery(batteries: any[] | null | undefined) {
  const known = batteries?.filter((b) => b.percent !== null) ?? [];
  if (!known.length) return null;
  const size = (b: any) => (known.every((k) => k.full_wh) ? b.full_wh : 1);
  const total = known.reduce((sum, b) => sum + size(b), 0);
  return {
    percent: Math.round(known.reduce((sum, b) => sum + b.percent * size(b), 0) / total),
    charging: known.some((b) => b.status === "Charging"),
  };
}

export function keyboardLevels(max: number): Array<[string, number]> {
  if (max === 1) return [["Off", 0], ["On", 1]];
  const names = ["Off", "Low", "Medium", "High"].slice(0, max + 1);
  return names.map((name, i) => [name, max > 3 ? Math.round((max * i) / 3) : i]);
}

export const batteryLevel = (percent: number) => (percent <= 10 ? "critical" : percent <= 25 ? "warning" : "");

export function lowestBattery(device: any): number | null {
  const buds = [device.parts?.left, device.parts?.right].filter(Boolean).map((part) => part.battery);
  return buds.length ? Math.min(...buds) : device.battery;
}

export function volumeIcon(device: any) {
  if (device.muted) return "\ue202";
  return device.headphone ? "\ue04d" : ["\ue204", "\ue050", "\ue203"][Math.min(2, Math.floor(device.volume / 33))];
}

export function deviceIcon(icon: string) {
  if (icon.startsWith("audio")) return "\ue04d";
  if (icon === "input-gaming") return "\ue19d";
  if (icon === "computer") return "\ue1d8";
  return "\ue00b";
}
