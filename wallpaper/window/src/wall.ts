// What a wallpaper is, and its .wall file. ../../src/Wall.zig reads and writes the same.

import { createTarGzip, parseTarGzip } from "nanotar";

/** The fields of ../../src/Options.zig, each also a command line flag. */
export interface Options {
  preset: "life" | "flowers";
  fps: number;
  hole: number;
  flower: string;
  spacing: number;
  seed: number;
}

export interface Wall {
  options: Options;
  shader?: string;
  /** A binary PPM file. */
  image?: Uint8Array;
}

export const defaults: Options = { preset: "life", fps: 30, hole: 60, flower: "mixed", spacing: 135, seed: 0 };

// Flowers.Choice in ../../src/Flowers.zig.
export const flowers = [
  "mixed", "peony", "daisy", "rose", "tulip", "bellflower", "sunflower", "poppy", "cosmos", "lily", "lotus", "cornflower",
  "hydrangea", "hibiscus", "dahlia", "pansy", "anemone", "plumeria", "daffodil", "iris", "lavender", "thistle", "dandelion",
  "fuchsia", "snowdrop",
];

export type Kind = "life" | "flowers" | "image" | "shader";

export const kindOf = (wall: Wall): Kind => (wall.shader !== undefined ? "shader" : wall.image ? "image" : wall.options.preset);

/** The line that a graphics driver's message is about: "0:12(5): error" from Mesa, "0(12) : error" from NVIDIA. */
export function wrongLine(problem: string): number | null {
  const [, line] = /\b0[:(](\d+)/.exec(problem) ?? [];
  return line ? Number(line) : null;
}

/** 0 would be another garden every time, which no command could show again. */
export const newSeed = () => 1 + Math.floor(Math.random() * 999_999);

export async function pack({ options, shader, image }: Wall): Promise<Blob> {
  const files: { name: string; data: string | Uint8Array }[] = [{ name: "wall.json", data: JSON.stringify(options, null, 2) }];
  if (shader !== undefined) files.push({ name: "shader.frag", data: shader });
  if (image) files.push({ name: "image.ppm", data: image });
  return new Blob([(await createTarGzip(files, { attrs: { mode: "644" } })) as Uint8Array<ArrayBuffer>]);
}

export async function unpack(file: Blob): Promise<Wall> {
  const wall: Wall = { options: defaults };
  for (const { name, data, text } of await parseTarGzip(await file.arrayBuffer())) {
    const is = name.replace(/^\.\//, "");
    if (is === "wall.json") wall.options = { ...defaults, ...JSON.parse(text) };
    if (is === "shader.frag") wall.shader = text;
    if (is === "image.ppm") wall.image = data;
  }
  return wall;
}

/** Larger ones only cost memory: no more is left of them than fills a 4K screen. */
const MOST = { width: 3840, height: 2160 };

/** Any image the browser can show, as the PPM that md-wallpaper reads. */
export async function toPpm(file: Blob): Promise<Uint8Array> {
  const image = await createImageBitmap(file);
  const scale = Math.min(1, Math.max(MOST.width / image.width, MOST.height / image.height));
  const width = Math.round(image.width * scale), height = Math.round(image.height * scale);
  const context = new OffscreenCanvas(width, height).getContext("2d", { alpha: false })!;
  context.imageSmoothingQuality = "high";
  context.drawImage(image, 0, 0, width, height);
  image.close();
  const rgba = context.getImageData(0, 0, width, height).data;
  const header = new TextEncoder().encode(`P6\n${width} ${height}\n255\n`);
  const ppm = new Uint8Array(header.length + width * height * 3);
  ppm.set(header);
  for (let from = 0, to = header.length; from < rgba.length; from += 4) {
    ppm[to++] = rgba[from];
    ppm[to++] = rgba[from + 1];
    ppm[to++] = rgba[from + 2];
  }
  return ppm;
}

/** The other way, to show it here. */
export function fromPpm(ppm: Uint8Array): ImageData {
  // As toPpm and md-wallpaper write it, without comments.
  const [header, width, height] = /^P6\s+(\d+)\s+(\d+)\s+255\s/.exec(new TextDecoder("latin1").decode(ppm.subarray(0, 64))) ?? [];
  if (!header) throw new Error("The image in this wallpaper can't be read.");
  const image = new ImageData(Number(width), Number(height));
  for (let from = header.length, to = 0; to < image.data.length; to += 4) {
    image.data[to] = ppm[from++];
    image.data[to + 1] = ppm[from++];
    image.data[to + 2] = ppm[from++];
    image.data[to + 3] = 255;
  }
  return image;
}

const quote = (path: string) => (/^[\w/.~-]+$/.test(path) ? path : `'${path.replaceAll("'", `'\\''`)}'`);

/** What shows this wallpaper from a terminal. Null while it needs a file that it isn't in yet. */
export function command(wall: Wall, file: string | null, live: boolean): string | null {
  const words = ["md-wallpaper"];
  const kind = kindOf(wall);
  if (file) words.push(quote(file));
  else if (kind === "life" || kind === "flowers") {
    const used: (keyof Options)[] = kind === "life" ? ["fps", "hole"] : ["flower", "spacing", "seed", "hole"];
    words.push("--preset", kind);
    for (const name of used) if (wall.options[name] !== defaults[name]) words.push(`--${name}`, String(wall.options[name]));
  } else return null;
  if (live) words.push("--live");
  return words.join(" ");
}
