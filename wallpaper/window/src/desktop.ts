// The wallpaper on the desktop, and the files it is in.

import { writeGrantBytes } from "../../../md-shared/ui/files";
import { pack, unpack, type Wall } from "./wall";

export type Status = "none" | "still" | "live";
export interface SavedWall { name: string; path: string }

const { aerogel } = window as any;

let folders: Promise<{ own: string; saved: string }> | undefined;
/** The roots in aerogel.cfg.json. */
const roots = () => folders ??= (async () => {
  await aerogel.ready;
  const { roots } = await aerogel.call("fs_roots", {});
  const find = (end: string) => roots.find(({ path }: { path: string }) => path.endsWith(end))?.path;
  const own = find("/md-wallpaper"), saved = find("/Wallpapers");
  if (!own || !saved) throw new Error("There is no ~/Pictures/Wallpapers folder.");
  return { own, saved };
})();

/** Answer.start_over in ../../src/Edit.zig. */
const START_OVER = 3;

/** md-wallpaper itself, with ../native.zig. Returns what it prints once the wallpaper shows. */
async function run(action: "live" | "still" | "edit" | "stop" | "status", input = ""): Promise<string> {
  await aerogel.ready;
  const { code, text } = await aerogel.call("wallpaper", { action, input });
  if (action === "edit" && code === START_OVER) return "start over";
  if (code !== 0) {
    // What is wrong with the shader is enough, without what that led to.
    const reason = text.replace(/^error: (can't draw the shader|stopped): .*$/gm, "").replace(/^error: /, "").trim();
    throw new Error(reason || text || "md-wallpaper stopped.");
  }
  return text;
}

export const status = () => run("status") as Promise<Status>;
export const stop = () => run("stop");
/** The one shown last. From live to still, this keeps the picture that is on the screen. */
export const showLast = (live: boolean) => run(live ? "live" : "still");

/** Only once it shows does it replace the one before, also as the one to show at login. */
export async function show(wall: Wall, live: boolean) {
  const path = `${(await roots()).own}/window.wall`;
  await write(path, await pack(wall));
  await run(live ? "live" : "still", path);
}

/** Changes the shader or the options of the live one at once, and only if the shader compiles. False if that
 *  takes `show`. Doesn't save it: `keep` does. */
export async function edit({ options, shader }: Wall): Promise<boolean> {
  return (await run("edit", JSON.stringify({ options, shader: shader ?? null }))) !== "start over";
}

export interface PreviewFrame {
  shader: string;
  width: number;
  height: number;
  /** From 0. At 0 a shader that reads `previous` starts from black. */
  frame: number;
  seconds: number;
  /** In pixels of the picture, from its top left. */
  pointer: [number, number] | null;
  hole: number;
}

/** One picture of a shader, drawn by `md-wallpaper --preview` without touching the desktop, or what is wrong
 *  with it. `image` is a PPM file, only when it is new. */
export async function preview(frame: PreviewFrame, image?: Uint8Array): Promise<{ pixels: Uint8Array } | { problem: string }> {
  await aerogel.ready;
  const reply = await aerogel.call("preview", { json: JSON.stringify(frame), image: image ?? new Uint8Array(0) });
  return reply.problem ? { problem: reply.problem } : { pixels: reply.pixels };
}

/** Makes what already shows the one to show at login, and to go on from in the other mode. */
export async function keep(wall: Wall) {
  await write(`${(await roots()).own}/current.wall`, await pack(wall));
}

/** The one shown last, or null if there was none. */
export async function last(): Promise<Wall | null> {
  const path = `${(await roots()).own}/current.wall`;
  return (await aerogel.call("fs_stat", { path })).exists ? read(path) : null;
}

export async function list(): Promise<SavedWall[]> {
  const { saved } = await roots();
  const { entries } = await aerogel.call("fs_list", { path: saved });
  return entries
    .filter(({ name, kind }: { name: string; kind: string }) => kind === "file" && name.endsWith(".wall"))
    .map(({ name }: { name: string }) => ({ name: name.slice(0, -".wall".length), path: `${saved}/${name}` }));
}

export async function read(path: string): Promise<Wall> {
  const grant = await aerogel.call("fs_open", { path });
  try {
    const response = await fetch(aerogel.fileUrl(grant.token));
    if (!response.ok) throw new Error(`Could not read ${path}`);
    return await unpack(await response.blob());
  } finally {
    void aerogel.call("fs_revoke", { token: grant.token });
  }
}

/** Returns its path. Replaces only `open`, the file that the wallpaper came from. */
export async function save(wall: Wall, name: string, open: string | null): Promise<string> {
  if (!name || name.startsWith(".") || name.includes("/")) throw new Error("That can't be the name of a file.");
  const path = `${(await roots()).saved}/${name}.wall`;
  if (path !== open && (await aerogel.call("fs_stat", { path })).exists) throw new Error(`There already is a wallpaper named ${name}.`);
  await write(path, await pack(wall));
  return path;
}

async function write(path: string, content: Blob) {
  if (!(await aerogel.call("fs_stat", { path })).exists) {
    // Empty at first: the content is streamed, as it may be too large for one message.
    const header = new TextEncoder().encode(JSON.stringify({ path }));
    const frame = new Uint8Array(4 + header.length);
    new DataView(frame.buffer).setUint32(0, header.length, true);
    frame.set(header, 4);
    await aerogel.callRaw("fs_save_as", frame);
  }
  const grant = await aerogel.call("fs_open", { path });
  try {
    await writeGrantBytes(grant, content, true);
  } finally {
    void aerogel.call("fs_revoke", { token: grant.token });
  }
}
