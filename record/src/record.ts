// Screen recording and screenshots with browser APIs only: getDisplayMedia captures, MediaRecorder encodes and writes the file.

import { writeGrantBytes } from "../../md-shared/ui/files";

const CONTAINERS = [
  { id: "mkv", name: "MKV", mime: "video/x-matroska" },
  { id: "mp4", name: "MP4", mime: "video/mp4" },
  { id: "webm", name: "WebM", mime: "video/webm" },
];
const CODECS = [
  { id: "avc1", name: "H.264" },
  { id: "hvc1", name: "HEVC" },
  { id: "vp8", name: "VP8" },
  { id: "vp9", name: "VP9" },
  { id: "av01", name: "AV1" },
];

const mimeType = (mime: string, codec: string) => `${mime};codecs=${codec}`;

/** What this browser can record: the containers, each with its codecs. */
export const formats = CONTAINERS.map((container) => ({
  ...container,
  codecs: CODECS.filter((codec) => MediaRecorder.isTypeSupported(mimeType(container.mime, codec.id))),
})).filter((container) => container.codecs.length);

export const frameRates = [15, 24, 30, 60];
// In Mbit/s. Chromium's default of 2.5 smears text.
export const bitrates = [4, 8, 16, 32];

// In seconds, to bring up what a screenshot should show.
export const delays = [0, 3, 10];

export interface Settings {
  container: string;
  codec: string;
  fps: number;
  mbps: number;
  delay: number;
}

/** `wanted`, with anything unknown or unsupported replaced. */
export function validSettings(wanted: Partial<Settings>): Settings {
  const container = formats.find(({ id }) => id === wanted.container) ?? formats[0];
  const codec = container?.codecs.find(({ id }) => id === wanted.codec) ?? container?.codecs[0];
  return {
    container: container?.id ?? "",
    codec: codec?.id ?? "",
    fps: frameRates.includes(wanted.fps!) ? wanted.fps! : 30,
    mbps: bitrates.includes(wanted.mbps!) ? wanted.mbps! : 8,
    delay: delays.includes(wanted.delay!) ? wanted.delay! : 3,
  };
}

/** A part of the picture, in fractions of its width and height. */
export interface Region {
  x: number;
  y: number;
  width: number;
  height: number;
}

// Chromium only, and not in TypeScript's DOM types.
declare const MediaStreamTrackProcessor: new (init: { track: MediaStreamTrack }) => { readable: ReadableStream<VideoFrame> };
declare const MediaStreamTrackGenerator: new (init: { kind: "video" }) => MediaStreamTrack & { writable: WritableStream<VideoFrame> };

/** Asks for a screen or window, in the desktop's own picker. Needs a user gesture. */
export function capture(): Promise<MediaStream> {
  return navigator.mediaDevices.getDisplayMedia({ video: { frameRate: Math.max(...frameRates) }, audio: false });
}

/** A new file in the browser's own storage, on disk, for `save` to move once it is complete. */
export async function temporaryFile(): Promise<FileSystemFileHandle> {
  return (await navigator.storage.getDirectory()).getFileHandle("recording", { create: true });
}

/** Saves a recording in ~/Videos. Returns its path. */
export function saveRecording(recording: Blob, settings: Settings): Promise<string> {
  return save(recording, "Videos", "Recording", settings.container);
}

/** Saves under a new name in the user's `folder`, one of the roots in aerogel.cfg.json. No dialog. */
async function save(content: Blob, folder: string, prefix: string, extension: string): Promise<string> {
  const { aerogel } = window as any;
  await aerogel.ready;
  const { roots } = await aerogel.call("fs_roots", {});
  const root = roots.find(({ path }: { path: string }) => path.endsWith(`/${folder}`));
  if (!root) throw new Error(`There is no ${folder} folder.`);
  const now = new Date();
  const local = new Date(now.getTime() - now.getTimezoneOffset() * 60_000);
  const stamp = local.toISOString().slice(0, 19).replace("T", " ").replaceAll(":", "-");
  const path = `${root.path}/${prefix} ${stamp}.${extension}`;
  // An empty file first, which never replaces one, then its content, streamed rather than held in memory.
  const header = new TextEncoder().encode(JSON.stringify({ path }));
  const frame = new Uint8Array(4 + header.length);
  new DataView(frame.buffer).setUint32(0, header.length, true);
  frame.set(header, 4);
  await aerogel.callRaw("fs_save_as", frame);
  const grant = await aerogel.call("fs_open", { path });
  try {
    if (!await writeGrantBytes(grant, content)) throw new Error(`${path} was changed by something else.`);
  } finally {
    void aerogel.call("fs_revoke", { token: grant.token });
  }
  return path;
}

/** The size in pixels of `region`. H.264 needs even numbers. */
export function outputSize(region: Region, width: number, height: number) {
  const even = (n: number) => Math.max(2, Math.floor(n / 2) * 2);
  return { width: even(region.width * width), height: even(region.height * height) };
}

/** `source`, cut down to `region`. Ends when `source` does. */
function crop(source: MediaStreamTrack, region: Region): MediaStreamTrack {
  const output = new MediaStreamTrackGenerator({ kind: "video" });
  let canvas: OffscreenCanvas | undefined;
  let context: OffscreenCanvasRenderingContext2D;
  const cut = new TransformStream<VideoFrame, VideoFrame>({
    transform(frame, controller) {
      try {
        const { displayWidth: width, displayHeight: height, timestamp } = frame;
        if (!canvas) {
          const size = outputSize(region, width, height);
          canvas = new OffscreenCanvas(size.width, size.height);
          context = canvas.getContext("2d", { alpha: false })!;
        }
        // A canvas, since frames with a smaller `visibleRect` are recorded as black (Chromium 159).
        context.drawImage(frame, region.x * width, region.y * height, region.width * width, region.height * height,
          0, 0, canvas.width, canvas.height);
        controller.enqueue(new VideoFrame(canvas, { timestamp }));
      } finally {
        frame.close();
      }
    },
  });
  new MediaStreamTrackProcessor({ track: source }).readable
    .pipeThrough(cut)
    .pipeTo(output.writable)
    .catch(() => source.stop());
  return output;
}

/** What `stream` shows `delay` seconds from now. */
export async function takeStill(stream: MediaStream, delay: number): Promise<ImageBitmap> {
  const [track] = stream.getVideoTracks();
  const reader = new MediaStreamTrackProcessor({ track }).readable.getReader();
  let latest: VideoFrame | undefined;
  let due = false;
  // A still screen may send no new frames, so the latest one is kept. Cancelling ends a waiting read.
  const timer = setTimeout(() => {
    due = true;
    if (latest) void reader.cancel();
  }, delay * 1000);
  try {
    while (!due || !latest) {
      const { value, done } = await reader.read();
      if (done) break;
      latest?.close();
      latest = value;
    }
    if (!latest) throw new Error("Sharing ended before the screenshot was taken.");
    return await createImageBitmap(latest);
  } finally {
    clearTimeout(timer);
    latest?.close();
    void reader.cancel();
  }
}

/** `region` of `still` as a PNG. */
function png(still: ImageBitmap, region: Region | null): Promise<Blob> {
  const { width, height } = region ? outputSize(region, still.width, still.height) : still;
  const canvas = new OffscreenCanvas(width, height);
  // Whole pixels, so that text isn't blurred.
  canvas.getContext("2d", { alpha: false })!.drawImage(still,
    -Math.round((region?.x ?? 0) * still.width), -Math.round((region?.y ?? 0) * still.height));
  return canvas.convertToBlob({ type: "image/png" });
}

/** Puts `region` of `still` on the clipboard. Needs a user gesture. */
export function copyStill(still: ImageBitmap, region: Region | null): Promise<void> {
  return navigator.clipboard.write([new ClipboardItem({ "image/png": png(still, region) })]);
}

/** Saves `region` of `still` in ~/Pictures/Screenshots. Returns its path. */
export async function saveStill(still: ImageBitmap, region: Region | null): Promise<string> {
  return save(await png(still, region), "Pictures/Screenshots", "Screenshot", "png");
}

export interface Recording {
  stop: () => void;
  /** Resolves once the file is complete, whether by `stop` or because sharing ended. */
  done: Promise<void>;
}

/** Records `stream` into `file` as it goes, so a long recording doesn't fill memory. */
export async function record(
  stream: MediaStream, file: FileSystemFileHandle, region: Region | null, settings: Settings,
): Promise<Recording> {
  const writable = await file.createWritable();
  try {
    const [source] = stream.getVideoTracks();
    if (source.readyState === "ended") throw new Error("Sharing ended before the recording started.");
    source.contentHint = "detail";
    await source.applyConstraints({ frameRate: settings.fps });
    const track = region ? crop(source, region) : source;
    const recorder = new MediaRecorder(new MediaStream([track]), {
      mimeType: mimeType(formats.find(({ id }) => id === settings.container)!.mime, settings.codec),
      videoBitsPerSecond: settings.mbps * 1_000_000,
    });

    const done = new Promise<void>((resolve, reject) => {
      let writes = Promise.resolve();
      let failure: unknown;
      const stop = () => { if (recorder.state !== "inactive") recorder.stop(); };
      recorder.ondataavailable = ({ data }) => {
        writes = writes.then(() => writable.write(data)).catch((err) => {
          failure ??= err;
          stop();
        });
      };
      recorder.onerror = (event) => { failure ??= (event as ErrorEvent).error; };
      recorder.onstop = async () => {
        await writes;
        try {
          // Closing puts the file in place, so what was recorded before an error is kept.
          await writable.close();
        } catch (err) {
          failure ??= err;
        }
        if (failure) reject(failure);
        else resolve();
      };
    });
    recorder.start(1000);
    return { stop: () => { if (recorder.state !== "inactive") recorder.stop(); }, done };
  } catch (err) {
    await writable.abort().catch(() => {});
    throw err;
  }
}
