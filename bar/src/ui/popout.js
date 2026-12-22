// The popout panel under the right end of the bar, one at a time. It is part of the bar's own
// page: md-bar tells md-layer-proxy how tall the surface must be and which part of it takes
// input.

import { effect, signal } from "./ui/signals.js";
import { rpc } from "./common.js";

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
/** How long the pointer rests on a stats readout before it opens. */
const OPEN_MS = 60;
/** How long after the pointer leaves both readout and panel they close. */
const HOVER_CLOSE_MS = 350;
const CLICK_CLOSE_MS = 700;

/** {name, hover} or null. A hover panel follows the pointer and never takes the keyboard. */
export const shown = signal(null);

/** The pointer is on a readout that opens by click. */
const armed = signal(false);

let openTimer = 0;
let closeTimer = 0;
/** A button is held down in the panel, e.g. on a slider: the pointer may stray. */
let dragging = false;

function show(next) {
  clearTimeout(openTimer);
  clearTimeout(closeTimer);
  dragging = false;
  shown.value = next;
}

export const closePanel = () => show(null);

export function togglePanel(name) {
  const open = shown.peek();
  show(open?.name === name && !open.hover ? null : { name, hover: false });
}

function closeSoon() {
  clearTimeout(closeTimer);
  const open = shown.peek();
  if (open && !dragging) closeTimer = setTimeout(closePanel, open.hover ? HOVER_CLOSE_MS : CLICK_CLOSE_MS);
}

/** Handlers for the bar readout of a panel; `hover` ones also open it by resting there. */
export function readout(name, { hover = false, prefetch } = {}) {
  return {
    "data-readout": true,
    onMouseEnter: () => {
      // niri gives a panel the keyboard only if the surface already accepts it when clicked.
      // Without the keyboard, a click elsewhere couldn't close the panel.
      if (!hover) armed.value = true;
      prefetch?.();
      const open = shown.peek();
      if (open?.name === name) clearTimeout(closeTimer);
      else if (hover && (!open || open.hover)) {
        clearTimeout(openTimer);
        openTimer = setTimeout(show, OPEN_MS, { name, hover: true });
      }
    },
    onMouseLeave: () => {
      armed.value = false;
      clearTimeout(openTimer);
      if (shown.peek()?.name === name) closeSoon();
    },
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
    if (shown.peek()?.hover === false && !e.target.closest(".panel, [data-readout]")) closePanel();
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
  window.addEventListener("blur", () => shown.peek()?.hover === false && closePanel());

  // One request at a time, so a quick close can't overtake the open before it.
  let sent = Promise.resolve();
  effect(() => {
    const open = shown.value;
    const ready = armed.value;
    let surface = { height: BAR, keyboard: ready ? 1 : 0 };
    if (open) {
      const [w, h] = sizes[open.name];
      surface = { height: BAR + GAP + h, keyboard: ready || !open.hover ? 1 : 0, x: window.innerWidth - GAP - w, y: BAR, w, h: GAP + h };
    }
    sent = sent.then(() => rpc("/_md/action", { action: "surface", ...surface })).catch(() => {});
  });
}
