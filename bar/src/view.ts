// Which windows are in view. niri doesn't tell how far a workspace is scrolled, so this follows
// its rule: it scrolls only until the focused column is visible. Scrolling by hand goes unnoticed
// until a window out of view is focused. Gaps aren't counted, as in screens.ts.

import { screens, type Tile } from "./screens";

type Window = Tile & { focused: boolean };

interface Scroll {
  /** The left edge of the view, and the last focused window with its own left edge. */
  x: number;
  id: number;
  left: number;
  /** Set while the focused window is a new one: closing it scrolls back to here. */
  back?: number;
}

/** Left edges of a workspace's tiled windows. */
function edges<T extends Tile>(windows: T[], workspace: number | null): Map<number, { left: number; w: T }> {
  const result = new Map<number, { left: number; w: T }>();
  let left = 0;
  let column: T | undefined;
  for (const w of windows) {
    if (!w.pos || w.workspace_id !== workspace) continue;
    if (column && column.pos![0] !== w.pos[0]) left += column.width;
    if (column?.pos![0] !== w.pos[0]) column = w;
    result.set(w.id, { left, w });
  }
  return result;
}

export class View {
  private scrolls = new Map<number | null, Scroll>();
  private known = new Set<number>();

  constructor(private width: () => number) {}

  /** Scrolls as niri does when `id` gets the focus. */
  focus(windows: Tile[], id: number) {
    const target = windows.find((w) => w.id === id);
    if (!target?.pos) return;
    const tiles = edges(windows, target.workspace_id);
    const { left } = tiles.get(id)!;
    const width = this.width();
    const old = this.scrolls.get(target.workspace_id);
    let x: number;
    let back: number | undefined;
    if (!old) {
      x = tiles.get(screens(windows, width).find((s) => s.includes(target))![0].id)!.left;
    } else {
      // What was focused stays in place when columns before it come, go or change size.
      const before = tiles.get(old.id);
      x = before ? old.x + before.left - old.left : (old.back ?? old.x);
      if (old.id === id) back = old.back;
      else if (before && !this.known.has(id)) back = x;
    }
    const right = left + target.width;
    if (target.width >= width) x = left;
    else if (left < x) x = left;
    else if (right > x + width) x = right - width;
    this.scrolls.set(target.workspace_id, { x, id, left, back });
  }

  /** The windows in view on each workspace, after a change to `windows`. */
  follow(windows: Window[]): Set<number> {
    const visible = new Set(windows.filter((w) => !w.pos).map((w) => w.id));
    for (const workspace of new Set(windows.map((w) => w.workspace_id))) {
      const tiles = edges(windows, workspace);
      const scroll = this.scrolls.get(workspace);
      const focused = [...tiles.values()].find(({ w }) => w.focused)?.w.id;
      // Without a focus here, only keep up with changes to the columns.
      const id = focused ?? (scroll && tiles.has(scroll.id) ? scroll.id : undefined);
      if (id === undefined) continue;
      this.focus(windows, id);
      const { x } = this.scrolls.get(workspace)!;
      // Widths are rounded, hence the pixel per column.
      for (const { left, w } of tiles.values()) {
        const slack = tiles.size;
        if (left >= x - slack && left + w.width <= x + this.width() + slack) visible.add(w.id);
      }
      visible.add(id);
    }
    this.known = new Set(windows.map((w) => w.id));
    return visible;
  }
}
