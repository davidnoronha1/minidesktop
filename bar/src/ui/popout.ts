// The popout panel under the right end of the bar, one at a time.

import { effect, signal } from "@aerogel/ui/signals";
import { command, sendAction, state } from "./common";

const BAR = 34;
const GAP = 6;
const widths: Record<string, number> = {
  bluetooth: 360,
  audio: 360,
  brightness: 300,
  battery: 340,
  cpu: 340,
  memory: 340,
  vram: 340,
};
const watches: Record<string, string[]> = {
  bluetooth: ["bluetooth"],
  brightness: ["keyboard"],
  battery: ["power", "bluetooth"],
  cpu: ["activity"],
  memory: ["activity"],
  vram: ["activity"],
};
const MAX_HEIGHT = 520;
export const widthOf = (name: string) => (name.startsWith("tray:") ? 300 : widths[name]);
const OPEN_MS = 30;
const CLOSE_MS = 400;
const LEAVE_MS = 110;

export const unfolded = signal(new Set<string>());
export const submenuKey = (entry: any) => `${entry.depth} ${entry.label}`;

export function visibleEntries(menu: any[]) {
  let hidden = Infinity;
  return menu.filter((entry) => {
    if (entry.depth > hidden) return false;
    hidden = entry.submenu && !unfolded.value.has(submenuKey(entry)) ? entry.depth : Infinity;
    return true;
  });
}

export const trayItem = (name: string) =>
  name.startsWith("tray:") ? state.tray.value?.find((item: any) => `tray:${item.id}` === name) : null;

export const shown = signal<{ name: string; x: number; slide: boolean } | null>(null);
export const placed = signal<{ x: number; w: number } | null>(null);
export const contentHeight = signal(0);
const armed = signal("");
export const leaving = signal(false);

let leaveTimer = 0;
let openTimer = 0;
let closeTimer = 0;
let dragging = false;

export function show(next: { name: string; x: number } | null) {
  clearTimeout(openTimer);
  clearTimeout(closeTimer);
  dragging = false;
  const open = shown.peek();
  if (!next) {
    if (!open || leaving.peek()) return;
    leaving.value = true;
    leaveTimer = window.setTimeout(() => {
      leaving.value = false;
      shown.value = null;
      placed.value = null;
      contentHeight.value = 0;
    }, LEAVE_MS);
    return;
  }
  clearTimeout(leaveTimer);
  leaving.value = false;
  shown.value = { ...next, slide: open?.name === next.name ? open.slide : !open };
}

const current = () => (leaving.peek() ? null : shown.peek());

function closeSoon() {
  clearTimeout(closeTimer);
  if (shown.peek() && !dragging) closeTimer = window.setTimeout(show, CLOSE_MS, null);
}

function place(name: string, element: Element) {
  const box = element.getBoundingClientRect();
  const width = widthOf(name);
  const x = Math.round(box.left + box.width / 2 - width / 2);
  return { name, x: Math.max(GAP, Math.min(x, window.innerWidth - GAP - width)) };
}

export function readout(name: string) {
  return {
    "data-readout": true,
    onMouseEnter: (e: MouseEvent) => {
      armed.value = name;
      clearTimeout(openTimer);
      if (current()?.name === name) clearTimeout(closeTimer);
      else if (!dragging) openTimer = window.setTimeout(show, OPEN_MS, place(name, e.currentTarget as Element));
    },
    onMouseLeave: () => {
      armed.value = "";
      clearTimeout(openTimer);
      if (shown.peek()?.name === name) closeSoon();
    },
    onClick: (e: MouseEvent) => show(place(name, e.currentTarget as Element)),
  };
}

export const panelEvents = {
  onMouseEnter: () => {
    clearTimeout(openTimer);
    clearTimeout(closeTimer);
  },
  onMouseLeave: closeSoon,
  onPointerDown: () => {
    dragging = true;
  },
};

export function watchPanels() {
  document.documentElement.addEventListener("mouseleave", () => {
    armed.value = "";
    closeSoon();
  });
  window.addEventListener("pointerdown", (e) => {
    if (shown.peek() && !(e.target as Element)?.closest("[data-panel], [data-readout]")) show(null);
  });
  const release = (e: PointerEvent) => {
    if (!dragging) return;
    dragging = false;
    if (!(e.target as Element)?.closest?.("[data-panel]:hover")) closeSoon();
  };
  window.addEventListener("pointerup", release);
  window.addEventListener("pointercancel", release);
  window.addEventListener("keydown", (e) => e.key === "Escape" && show(null));
  window.addEventListener("blur", () => show(null));

  let menu = "";
  effect(() => {
    const name = shown.value?.name ?? "";
    const next = name.startsWith("tray:") ? name.slice(5) : "";
    if (next === menu) return;
    menu = next;
    unfolded.value = new Set();
    if (next) sendAction("tray-menu", { id: next });
    else sendAction("tray-menu-close");
  });

  let sent: Promise<unknown> = Promise.resolve();

  let watched: string | null = null;
  effect(() => {
    const names = [shown.value?.name, armed.value];
    const topics = [...new Set(names.flatMap((name) => (name ? watches[name] ?? [] : [])))].sort();
    if (topics.join() === watched) return;
    watched = topics.join();
    sent = sent.then(() => command("watch", topics));
  });

  let last = "";
  effect(() => {
    const open = shown.value;
    const wanted = armed.value !== "" || open !== null;
    let surface: Record<string, number> = { height: wanted ? BAR + GAP + MAX_HEIGHT : BAR, keyboard: wanted ? 1 : 0 };
    const at = placed.value;
    if (open && at && contentHeight.value) {
      surface = { ...surface, x: at.x, y: BAR, w: at.w, h: GAP + contentHeight.value + 2 };
    }
    const body = JSON.stringify(surface);
    if (body === last) return;
    last = body;
    sent = sent.then(() => sendAction("surface", surface));
  });
}
