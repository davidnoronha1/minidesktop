import { useEvent } from "@aerogel/ui";

const TAKES_KEYS = "input, textarea, [role=combobox], [role=listbox], [role=menu]";

/** Single-key shortcuts of a view, by KeyboardEvent.key. */
export function useKeys(active: boolean, keys: Record<string, () => void>) {
  useEvent(window, "keydown", (e: KeyboardEvent) => {
    if (!active || e.ctrlKey || e.metaKey || e.altKey) return;
    if ((e.target as HTMLElement).closest?.(TAKES_KEYS)) return;
    keys[e.key]?.();
  });
}
