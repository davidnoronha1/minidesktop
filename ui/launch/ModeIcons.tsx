import { signal } from "@aerogel/ui/signals";
import { AppWindow, Calculator, Globe, Search } from "lucide-preact";
import { useEffect } from "preact/hooks";
import type { Host } from "../../launch/src/host";

export const modeIcons = {
  apps: <AppWindow />,
  bangs: <Globe />,
  math: <Calculator />,
  web: <Search />,
};

/** By application; undefined until asked for, null without one. */
const icons = signal<Record<string, string | null>>({});
let wanted: string[] = [];

/** Asks for the icons of all rows drawn together in one call. */
function wantIcon(id: string, host: Host<"apps.icons">) {
  if (id in icons.peek() || wanted.includes(id)) return;
  if (wanted.push(id) > 1) return;
  setTimeout(async () => {
    const ids = wanted;
    wanted = [];
    const found = await host("apps.icons", { ids }).catch(() => ({}) as Record<string, string>);
    icons.value = { ...icons.peek(), ...Object.fromEntries(ids.map((id) => [id, found[id] ?? null])) };
  });
}

export function AppIcon({ id, host }: { id: string; host: Host<"apps.icons"> }) {
  useEffect(() => wantIcon(id, host), [id]);
  const url = icons.value[id];
  if (url === undefined) return null;
  return url ? <img src={url} alt="" /> : <AppWindow />;
}
