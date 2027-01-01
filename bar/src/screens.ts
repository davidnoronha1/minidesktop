// Which windows fill a screen together.

export interface Tile {
  id: number;
  workspace_id: number | null;
  /** Column and row; null for a floating window. */
  pos: [number, number] | null;
  width: number;
}

/**
 * Splits windows, in niri's order, into screenfuls: columns from the left for as long as they fit.
 * niri doesn't tell its gaps, so they aren't counted. A floating window is on its own.
 */
export function screens<T extends Tile>(windows: T[], screenWidth: number): T[][] {
  const list: T[][] = [];
  let used = 0;
  let last: T | undefined;
  for (const w of windows) {
    const beside = last?.pos && w.pos && last.workspace_id === w.workspace_id;
    const sameColumn = beside && last!.pos![0] === w.pos![0];
    const width = sameColumn ? 0 : w.width;
    if (beside && used + width <= screenWidth) {
      list.at(-1)!.push(w);
      used += width;
    } else {
      list.push([w]);
      used = w.width;
    }
    last = w;
  }
  return list;
}

/**
 * The windows to focus, in order, to get to `id` with its whole screen in view.
 * niri scrolls only until the focused column is visible, so both ends go first.
 */
export function focusOrder(screen: Tile[], id: number): number[] {
  const ends = [screen[0].id, screen.at(-1)!.id].filter((end) => end !== id);
  return [...new Set(ends), id];
}
