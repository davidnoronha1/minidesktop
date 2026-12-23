// The popout panel under the right end of the bar, one at a time. It is part of the bar's own
// page: md-bar tells md-layer-proxy how tall the surface must be and which part of it takes
// input.

import { effect, signal } from "./ui/signals.js";
import { command, rpc, sendAction, state } from "./common.js";

const BAR = 34;
const GAP = 6;
/** Panel widths. Heights follow the content, up to MAX_HEIGHT, past which it scrolls. */
const widths = { bluetooth: 360, audio: 360, brightness: 300, battery: 340, cpu: 340, memory: 340, vram: 340 };
/** The figures each panel needs that md-bar doesn't otherwise keep up to date. */
const watches = {
  bluetooth: ["bluetooth"], brightness: ["keyboard"], battery: ["power", "bluetooth"],
  cpu: ["activity"], memory: ["activity"], vram: ["activity"],
};
/** The same as in panel.css. */
const MAX_HEIGHT = 520;
/** A tray menu's panel is named "tray:" and the item's id. */
export const widthOf = (name) => (name.startsWith("tray:") ? 300 : widths[name]);
/** How long the pointer rests on a readout before its panel opens: enough to ignore one passing by. */
const OPEN_MS = 30;
/** How long after the pointer leaves both readout and panel it closes. */
const CLOSE_MS = 400;
/** How long the panel takes to slide back up; the same as in panel.css. */
const LEAVE_MS = 110;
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

export const trayItem = (name) => name.startsWith("tray:") ? state.tray.value?.find((item) => `tray:${item.id}` === name) : null;

/** {name, x, slide} or null. `slide` is set for a panel that comes out of the bar rather than
    replacing another. */
export const shown = signal(null);

/** {x, w} of the panel as drawn, which trails `shown` while a tray menu is on its way. */
export const placed = signal(null);
/** The height of the drawn panel's content. */
export const contentHeight = signal(0);

/** Name of the readout the pointer is on, or "". */
const armed = signal("");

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
      placed.value = null;
      contentHeight.value = 0;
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
  const width = widthOf(name);
  const x = Math.round(box.left + box.width / 2 - width / 2);
  return { name, x: Math.max(GAP, Math.min(x, window.innerWidth - GAP - width)) };
}

/** Handlers for the bar readout of a panel. */
export function readout(name) {
  return {
    "data-readout": true,
    onMouseEnter: (e) => {
      armed.value = name;
      clearTimeout(openTimer);
      if (current()?.name === name) clearTimeout(closeTimer);
      else if (!dragging) openTimer = setTimeout(show, OPEN_MS, place(name, e.currentTarget));
    },
    onMouseLeave: () => {
      armed.value = "";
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
    armed.value = "";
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

  // From the moment the pointer reaches a readout, so the figures are there when it opens.
  let watched = null;
  effect(() => {
    const names = [shown.value?.name, armed.value];
    const topics = [...new Set(names.flatMap((name) => watches[name] ?? []))].sort();
    if (topics.join() === watched) return;
    watched = topics.join();
    sent = sent.then(() => command("watch", topics));
  });

  let last = "";
  effect(() => {
    const open = shown.value;
    // niri gives the keyboard only to a surface that already accepts it when clicked; with
    // it, Esc and a click elsewhere close the panel.
    const wanted = armed.value !== "" || open !== null;
    // Always the tallest, so a panel changing height needs no resize of the surface.
    let surface = { height: wanted ? BAR + GAP + MAX_HEIGHT : BAR, keyboard: wanted ? 1 : 0 };
    const at = placed.value;
    if (open && at && contentHeight.value) {
      // 1 px of border above and below the content.
      surface = { ...surface, x: at.x, y: BAR, w: at.w, h: GAP + contentHeight.value + 2 };
    }
    const body = JSON.stringify(surface);
    if (body === last) return;
    last = body;
    sent = sent.then(() => rpc("/_md/action", { action: "surface", ...surface })).catch(() => {});
  });
}
