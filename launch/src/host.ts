import { connect, type Client, type LauncherCommands } from "../../md-shared/ui/capabilities";
export type { AppInfo, TabInfo, TabList, WindowInfo, WindowList } from "../../md-shared/ui/capabilities";
export type { DirEntry, FileMatch } from "../../md-shared/ui/files";

export interface HostFunctions extends LauncherCommands {
  /** What md-launch was started with, such as "@c", or empty. */
  "startup.query": (args: Record<string, never>) => string;
}

export type HostFunction = keyof HostFunctions;

export type Host<Needs extends HostFunction = HostFunction> = Client<HostFunctions, Needs>;
export const connectHost = connect<HostFunctions>;

/** A `host` that refuses everything a mode didn't ask for in its `needs`. */
export function limit<Needs extends HostFunction>(host: Host, needs: readonly Needs[]): Host<Needs> {
  return (name, ...args) =>
    needs.includes(name) ? host(name, ...args) : Promise.reject(new Error(`${name} is not in the mode's needs`));
}
