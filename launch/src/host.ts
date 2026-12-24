// Calls to md-launch. The functions are the table in src/host.zig; their types are here.

export interface AppInfo {
  id: string;
  name: string;
  generic: string;
  keywords: string;
  uses: number;
}

export interface HostFunctions {
  "apps.list": (args?: {}) => AppInfo[];
  /** `data:` URLs by application id; one without an icon is left out. */
  "apps.icons": (args: { ids: string[] }) => Record<string, string>;
  "apps.launch": (args: { id: string }) => void;
  /** http and https only. */
  "open.url": (args: { url: string }) => void;
}

export type HostFunction = keyof HostFunctions;

/** Calls the functions named in `Needs`. */
export type Host<Needs extends HostFunction = HostFunction> = <F extends Needs>(
  name: F,
  ...args: Parameters<HostFunctions[F]>
) => Promise<ReturnType<HostFunctions[F]>>;

/** A `host` that refuses everything a mode didn't ask for in its `needs`. */
export function limit<Needs extends HostFunction>(host: Host, needs: readonly Needs[]): Host<Needs> {
  return (name, ...args) =>
    needs.includes(name) ? host(name, ...args) : Promise.reject(new Error(`${name} is not in the mode's needs`));
}

export function connectHost(): Host {
  const token = new URLSearchParams(location.search).get("k") ?? "";
  return async (name, ...args) => {
    const res = await fetch(`/_md/call/${name}`, {
      method: "POST",
      headers: { "Content-Type": "application/json", "X-MD-Token": token },
      body: JSON.stringify(args[0] ?? {}),
    });
    if (!res.ok) throw new Error(`${name}: ${await res.text()}`);
    return res.json();
  };
}
