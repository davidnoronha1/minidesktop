// The popout panel under the right end of the bar, one at a time. It is part of the bar's own
// page: md-bar tells md-layer-proxy how tall the surface must be and which part of it takes
// input.

import { effect, signal } from "./ui/signals.js";
import { rpc, sendAction, state } from "./common.js";

const BAR = 34;
const GAP = 6;
export const sizes = {
  bluetooth: [360, 440],
  audio: [360, 420],
  brightness: [300, 84],
  battery: [340, 420],
  cpu: [340, 200],
  memory: [340, 200],
  vram: [340, 200],
};
/** How long the pointer rests on a readout before its panel opens: enough to ignore one passing by. */
const OPEN_MS = 30;
/** How long after the pointer leaves both readout and panel it closes. */
const CLOSE_MS = 400;
/** How long the panel takes to slide back up; the same as in panel.css. */
const LEAVE_MS = 110;
/** The tallest a tray menu gets before it scrolls. */
const MENU_MAX = 520;
/** Heights of a menu's rows; the same as in panel.css. */
const ROW = 28;
const RULE = 9;

/** Submenus that are unfolded, by their label and depth. */
export const unfolded = signal(new Set());
export const submenuKey = (entry) => `${entry.depth} ${entry.label}`;

/** A menu's entries without what is inside folded submenus. */
export function visibleEntries(menu) {
  let hidden = Infinity;
  return menu.filter((entry) => {
    if (entry.depth > hidden) return false;
    hidden = entry.submenu && !unfolded.value.has(submenuKey(entry)) ? entry.depth : Infinity;
    return true;
  });
}

/** A tray menu's panel is named "tray:" and the item's id. */
export const trayItem = (name) => name.startsWith("tray:") ? state.tray.value?.find((item) => `tray:${item.id}` === name) : null;

/** [width, height], or null while a tray menu hasn't arrived. */
export function sizeOf(name) {
  if (!name.startsWith("tray:")) return sizes[name];
  const menu = trayItem(name)?.menu;
  if (!menu) return null;
  // 6 px of padding and a 1 px border, top and bottom.
  const rows = visibleEntries(menu).reduce((sum, entry) => sum + (entry.separator ? RULE : ROW), 14);
  return [300, Math.min(rows, MENU_MAX)];
}

/** The surface grows to this as the pointer arrives, so opening doesn't wait for a resize. */
const TALLEST = Math.max(MENU_MAX, ...Object.values(sizes).map(([, height]) => height));

/** {name, x, slide} or null. `slide` is set for a panel that comes out of the bar rather than
    replacing another. */
export const shown = signal(null);

/** The pointer is on a readout. */
const armed = signal(false);

/** The panel is sliding away. */
export const leaving = signal(false);

let leaveTimer = 0;
let openTimer = 0;
let closeTimer = 0;
/** A button is held down in the panel, e.g. on a slider: the pointer may stray. */
let dragging = false;

function show(next) {
  clearTimeout(openTimer);
  clearTimeout(closeTimer);
  dragging = false;
  const open = shown.peek();
  if (!next) {
    if (!open || leaving.peek()) return;
    leaving.value = true;
    leaveTimer = setTimeout(() => {
      leaving.value = false;
      shown.value = null;
    }, LEAVE_MS);
    return;
  }
  clearTimeout(leaveTimer);
  leaving.value = false;
  shown.value = { ...next, slide: open?.name === next.name ? open.slide : !open };
}

/** The panel that is open and staying. */
const current = () => (leaving.peek() ? null : shown.peek());

export const closePanel = () => show(null);

function closeSoon() {
  clearTimeout(closeTimer);
  if (shown.peek() && !dragging) closeTimer = setTimeout(closePanel, CLOSE_MS);
}

/** Where a panel sits: centred under its readout, so the pointer can go straight down into it. */
function place(name, element) {
  const box = element.getBoundingClientRect();
  const width = name.startsWith("tray:") ? 300 : sizes[name][0];
  const x = Math.round(box.left + box.width / 2 - width / 2);
  return { name, x: Math.max(GAP, Math.min(x, window.innerWidth - GAP - width)) };
}

/** Handlers for the bar readout of a panel. */
export function readout(name, { prefetch } = {}) {
  return {
    "data-readout": true,
    onMouseEnter: (e) => {
      armed.value = true;
      prefetch?.();
      clearTimeout(openTimer);
      if (current()?.name === name) clearTimeout(closeTimer);
      else if (!dragging) openTimer = setTimeout(show, OPEN_MS, place(name, e.currentTarget));
    },
    onMouseLeave: () => {
      armed.value = false;
      clearTimeout(openTimer);
      if (shown.peek()?.name === name) closeSoon();
    },
    // For a pointer that doesn't wait, or a touch screen.
    onClick: (e) => show(place(name, e.currentTarget)),
  };
}

/** Handlers for the panel itself. */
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
    armed.value = false;
    // The pointer can leave from the gap between bar and panel.
    closeSoon();
  });
  // A click on another part of the bar closes too.
  window.addEventListener("pointerdown", (e) => {
    if (shown.peek() && !e.target.closest(".panel, [data-readout]")) closePanel();
  });
  const release = (e) => {
    if (!dragging) return;
    dragging = false;
    if (!e.target.closest?.(".panel:hover")) closeSoon();
  };
  window.addEventListener("pointerup", release);
  window.addEventListener("pointercancel", release);
  window.addEventListener("keydown", (e) => e.key === "Escape" && closePanel());
  // Clicking anywhere else takes the keyboard away.
  window.addEventListener("blur", () => closePanel());

  // md-bar fetches a tray menu while its panel is wanted.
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

  // One request at a time, so a quick close can't overtake the open before it.
  let sent = Promise.resolve();
  let last = "";
  effect(() => {
    const open = shown.value;
    // niri gives the keyboard only to a surface that already accepts it when clicked; with
    // it, Esc and a click elsewhere close the panel.
    const wanted = armed.value || open !== null;
    let surface = { height: wanted ? BAR + GAP + TALLEST : BAR, keyboard: wanted ? 1 : 0 };
    const size = open && sizeOf(open.name);
    if (size) {
      const [w, h] = size;
      surface = { ...surface, x: open.x, y: BAR, w, h: GAP + h };
    }
    const body = JSON.stringify(surface);
    if (body === last) return;
    last = body;
    sent = sent.then(() => rpc("/_md/action", { action: "surface", ...surface })).catch(() => {});
  });
}
