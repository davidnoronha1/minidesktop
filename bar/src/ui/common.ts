// What the bar and its panels share: the channels md-bar's capabilities publish, and calls to them.

import { signal } from "@aerogel/ui/signals";

// Missing under `bun run dev`, where there is no native side.
const { aerogel } = window as any;

/** Undefined until the first value arrives, and null when the computer has no such thing. */
function follow(name: string) {
  const value = signal<any>(undefined);
  if (aerogel) new aerogel.Channel(name).onmessage = (event: MessageEvent) => (value.value = event.data);
  return value;
}

// One signal per channel: each component reads only its own.
export const state = {
  workspaces: follow("niri.workspaces"),
  windows: follow("niri.windows"),
  tray: follow("tray.items"),
  audio: follow("sysinfo.audio"),
  backlight: follow("sysinfo.backlight"),
  bluetooth: follow("sysinfo.bluetooth"),
  keyboard: follow("sysinfo.keyboard"),
  power: follow("sysinfo.power"),
  tailscale: follow("sysinfo.tailscale"),
  usage: follow("sysinfo.usage"),
  activity: follow("sysinfo.activity"),
  processor: follow("sysinfo.processor"),
};

/** Runs a capability's command: one of the `Command`s in niri/niri.zig, sysinfo/sysinfo.zig and tray/host.zig. */
export const call = (command: string, input?: unknown): Promise<void> | undefined =>
  aerogel?.call(command, input).catch(console.error);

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

/** The Radix colour for a battery's charge. */
export const batteryColor = (percent: number) => (percent <= 10 ? "red" : percent <= 25 ? "amber" : undefined);

export function lowestBattery(device: any): number | null {
  const buds = [device.parts?.left, device.parts?.right].filter(Boolean).map((part) => part.battery);
  return buds.length ? Math.min(...buds) : device.battery;
}
