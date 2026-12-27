// The popout panel under the right end of the bar, one at a time.

import { createPopout } from "@aerogel/ui/popout";
import { effect, signal } from "@aerogel/ui/signals";
import { call } from "./common";

const GAP = 6;
// Each panel's width, and what md-bar should watch closely while it is open. A panel with
// `more` grows when its readout is clicked, and then watches those too.
const panels: Record<string, { width: number; watch: string[]; more?: string[] }> = {
  bluetooth: { width: 360, watch: ["bluetooth"] },
  tailscale: { width: 340, watch: ["tailscale"] },
  audio: { width: 360, watch: [] },
  brightness: { width: 360, watch: ["keyboard"] },
  battery: { width: 340, watch: ["power", "gpu", "bluetooth"] },
  cpu: { width: 340, watch: ["activity"], more: ["processor"] },
  memory: { width: 340, watch: ["activity"] },
  vram: { width: 340, watch: ["activity"] },
};
const MAX_HEIGHT = 520;
export const widthOf = (name: string) => (name.startsWith("tray:") ? 300 : panels[name].width);
const OPEN_MS = 30;
const CLOSE_MS = 400;
const LEAVE_MS = 110;

export const shown = signal<{ name: string; x: number; slide: boolean; expanded?: boolean } | null>(null);
export const placed = signal<{ x: number; w: number } | null>(null);
export const contentHeight = signal(0);
const armed = signal("");
export const leaving = signal(false);

// Enable on-demand focus before the third press so the compositor can focus the game.
const gameFocus = signal(false);
let focusTimer = 0;
export function gameKeyboard(mode: "prepare" | "play" | "off") {
  clearTimeout(focusTimer);
  gameFocus.value = mode !== "off";
  if (mode === "prepare") focusTimer = window.setTimeout(() => gameKeyboard("off"), 800);
}

let leaveTimer = 0;
let openTimer = 0;
let closeTimer = 0;
let dragging = false;

export function show(next: { name: string; x: number; expanded?: boolean } | null) {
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
    onClick: (e: MouseEvent) => {
      const open = current();
      const expanded = !!panels[name]?.more && !(open?.name === name && open.expanded);
      show({ ...place(name, e.currentTarget as Element), expanded });
    },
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
    if (next) call("tray.menu", { id: next });
    else call("tray.menu_close");
  });

  let sent: Promise<unknown> = Promise.resolve();

  let watched: string | null = null;
  effect(() => {
    const names = [shown.value?.name, armed.value];
    const more = (shown.value?.expanded && panels[shown.value.name].more) || [];
    const topics = [...new Set([...names.flatMap((name) => panels[name ?? ""]?.watch ?? []), ...more])].sort();
    if (topics.join() === watched) return;
    watched = topics.join();
    sent = sent.then(() => call("sysinfo.watch", topics));
  });

  if (!("aerogel" in window)) return; // `bun run dev`
  // The transparent bottom row already contributes 1px to the vertical gap.
  const panel = createPopout({ gap: GAP - 1, maxHeight: MAX_HEIGHT });
  effect(() => {
    const open = shown.value;
    const at = placed.value;
    if (open && at && contentHeight.value) {
      // Measure at the animation's destination, including both borders.
      panel.show({ left: at.x, width: at.w, height: contentHeight.value + 2 });
    } else if (open || armed.value || gameFocus.value) {
      panel.prepare();
    } else {
      panel.hide();
    }
  });
}
