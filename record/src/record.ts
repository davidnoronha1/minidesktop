// Screen recording and screenshots with browser APIs only: getDisplayMedia captures, MediaRecorder encodes and writes the file.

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

/** Asks where to save a recording. Needs a user gesture. Null if cancelled. */
export function chooseFile(settings: Settings) {
  const { id, name, mime } = formats.find((format) => format.id === settings.container)!;
  return askWhere("Recording", "videos", `${name} video`, mime, id);
}

async function askWhere(
  prefix: string, folder: "videos" | "pictures", description: string, mime: string, extension: string,
): Promise<FileSystemFileHandle | null> {
  const now = new Date();
  const local = new Date(now.getTime() - now.getTimezoneOffset() * 60_000);
  const stamp = local.toISOString().slice(0, 19).replace("T", " ").replaceAll(":", "-");
  try {
    return await (window as any).showSaveFilePicker({
      id: folder === "videos" ? "recordings" : "screenshots",
      startIn: folder,
      suggestedName: `${prefix} ${stamp}.${extension}`,
      types: [{ description, accept: { [mime]: [`.${extension}`] } }],
    });
  } catch (err) {
    if ((err as DOMException).name === "AbortError") return null;
    throw err;
  }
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

/** Asks where to save, then writes `region` of `still`. Needs a user gesture. Null if cancelled. */
export async function saveStill(still: ImageBitmap, region: Region | null): Promise<FileSystemFileHandle | null> {
  const file = await askWhere("Screenshot", "pictures", "PNG image", "image/png", "png");
  if (!file) return null;
  const image = await png(still, region);
  const writable = await file.createWritable();
  try {
    await writable.write(image);
    await writable.close();
  } catch (err) {
    await writable.abort().catch(() => {});
    throw err;
  }
  return file;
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
