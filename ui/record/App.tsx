import { cx, TitleBar } from "@aerogel/ui";
import { Button, Flex, Select, Text } from "@radix-ui/themes";
import { Camera, Circle, Copy, Crop, MonitorUp, Save, Square, X } from "lucide-preact";
import type { ComponentChildren } from "preact";
import { useEffect, useRef, useState } from "preact/hooks";
import {
  bitrates, capture, copyStill, delays, formats, frameRates, outputSize, record, saveRecording, saveStill, takeStill, temporaryFile, validSettings,
  type Recording, type Region, type Settings,
} from "../../record/src/record";
import { Backdrop, behind } from "../Backdrop";
import LightRays from "../bits/LightRays";
import { DesktopTheme } from "../DesktopTheme";
import { Notice } from "../Notice";
import { ControlBar } from "../ViewerControls";
import { neutralButton } from "../controlStyles";
import styles from "./App.module.css";

/** Smaller drags are clicks, which clear the selection. */
const MIN_DRAG = 0.02;

const clock = (seconds: number) => `${Math.floor(seconds / 60)}:${String(seconds % 60).padStart(2, "0")}`;
const percent = (part: number) => `${part * 100}%`;

const SETTINGS_KEY = "settings";

/** What md-launch opened this for: choosing a source goes straight to a still, to select a part of. */
function purpose(launch?: { argv?: string[] }) {
  const recordArea = launch?.argv?.includes("--record-area") ?? false;
  return { recordArea, straightToStill: recordArea || (launch?.argv?.includes("--screenshot") ?? false) };
}

function savedSettings() {
  try {
    return validSettings(JSON.parse(localStorage.getItem(SETTINGS_KEY) ?? "{}"));
  } catch {
    return validSettings({});
  }
}

function Choice({ id, label, value, options, onChange }: {
  id: string;
  label: string;
  value: string | number;
  options: { value: string | number; name: string }[];
  onChange: (value: string) => void;
}) {
  return (
    <Select.Root size="2" value={String(value)} onValueChange={onChange}>
      <Select.Trigger id={id} aria-label={label} title={label} />
      <Select.Content>
        {options.map((option) => (
          <Select.Item key={option.value} value={String(option.value)}>{option.name}</Select.Item>
        ))}
      </Select.Content>
    </Select.Root>
  );
}

function Format({ settings, onChange }: { settings: Settings; onChange: (settings: Settings) => void }) {
  const set = (change: Partial<Settings>) => onChange(validSettings({ ...settings, ...change }));
  const codecs = formats.find(({ id }) => id === settings.container)?.codecs ?? [];
  return (
    <>
      <Choice id="container" label="File type" value={settings.container}
        options={formats.map(({ id, name }) => ({ value: id, name }))} onChange={(container) => set({ container })} />
      <Choice id="codec" label="Codec" value={settings.codec}
        options={codecs.map(({ id, name }) => ({ value: id, name }))} onChange={(codec) => set({ codec })} />
      <Choice id="fps" label="Frame rate" value={settings.fps}
        options={frameRates.map((fps) => ({ value: fps, name: `${fps} fps` }))} onChange={(fps) => set({ fps: Number(fps) })} />
      <Choice id="bitrate" label="Bit rate" value={settings.mbps}
        options={bitrates.map((mbps) => ({ value: mbps, name: `${mbps} Mbit/s` }))} onChange={(mbps) => set({ mbps: Number(mbps) })} />
      <Choice id="delay" label="Screenshot delay" value={settings.delay}
        options={delays.map((delay) => ({ value: delay, name: delay ? `${delay} s delay` : "No delay" }))}
        onChange={(delay) => set({ delay: Number(delay) })} />
    </>
  );
}

function Elapsed() {
  const [seconds, setSeconds] = useState(0);
  useEffect(() => {
    const start = performance.now();
    const timer = setInterval(() => setSeconds(Math.floor((performance.now() - start) / 1000)), 500);
    return () => clearInterval(timer);
  }, []);
  return <Text size="2" role="timer">{clock(seconds)}</Text>;
}

function Live({ stream, paused, onSize }: {
  stream: MediaStream;
  paused: boolean;
  onSize: (size: { width: number; height: number }) => void;
}) {
  const video = useRef<HTMLVideoElement>(null);
  useEffect(() => { video.current!.srcObject = stream; }, [stream]);
  // Drawing the preview while recording would only cost time, and show itself in a desktop recording.
  useEffect(() => {
    if (paused) video.current!.pause();
    else void video.current!.play().catch(() => {});
  }, [paused, stream]);

  return (
    <video ref={video} muted autoPlay playsInline onResize={(event) => {
      const { videoWidth: width, videoHeight: height } = event.currentTarget;
      if (width && height) onSize({ width, height });
    }} />
  );
}

function Still({ image }: { image: ImageBitmap }) {
  const canvas = useRef<HTMLCanvasElement>(null);
  useEffect(() => canvas.current!.getContext("2d")!.drawImage(image, 0, 0), [image]);
  return <canvas ref={canvas} width={image.width} height={image.height} />;
}

/** Shows `children`, to drag over for a selection. */
function Picture({ locked, region, onRegion, size, children }: {
  locked: boolean;
  region: Region | null;
  onRegion: (region: Region | null) => void;
  size: { width: number; height: number };
  children: ComponentChildren;
}) {
  const from = useRef<{ x: number; y: number } | null>(null);

  function point(event: PointerEvent) {
    const box = (event.currentTarget as HTMLElement).getBoundingClientRect();
    const clamp = (n: number) => Math.min(1, Math.max(0, n));
    return { x: clamp((event.clientX - box.left) / box.width), y: clamp((event.clientY - box.top) / box.height) };
  }

  function drag(event: PointerEvent) {
    if (!from.current) return;
    const { x, y } = point(event);
    const width = Math.abs(x - from.current.x), height = Math.abs(y - from.current.y);
    onRegion(width < MIN_DRAG || height < MIN_DRAG ? null
      : { x: Math.min(x, from.current.x), y: Math.min(y, from.current.y), width, height });
  }

  return (
    <div
      className={styles.picture}
      style={{ "--ratio": size.width / size.height }}
      data-locked={locked || undefined}
      onPointerDown={(event) => {
        if (locked || event.button !== 0) return;
        event.currentTarget.setPointerCapture(event.pointerId);
        from.current = point(event);
        onRegion(null);
      }}
      onPointerMove={drag}
      onPointerUp={() => { from.current = null; }}
      onPointerCancel={() => { from.current = null; }}
    >
      {children}
      {region && (
        <div className={styles.region} style={{
          left: percent(region.x), top: percent(region.y), width: percent(region.width), height: percent(region.height),
        }} />
      )}
    </div>
  );
}

export function App() {
  const [stream, setStream] = useState<MediaStream | null>(null);
  const [size, setSize] = useState({ width: 16, height: 9 });
  const [region, setRegion] = useState<Region | null>(null);
  const [recording, setRecording] = useState<Recording | null>(null);
  const [still, setStill] = useState<ImageBitmap | null>(null);
  const [{ recordArea, straightToStill }, setPurpose] = useState(() => purpose((window as any).aerogel?.launchArgs));
  const [settings, setSettings] = useState(savedSettings);
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState<{ text: string; error?: boolean } | null>(null);

  useEffect(() => localStorage.setItem(SETTINGS_KEY, JSON.stringify(settings)), [settings]);

  useEffect(() => {
    if (!recording) return;
    // The file is only complete after stopping.
    const warn = (event: BeforeUnloadEvent) => event.preventDefault();
    window.addEventListener("beforeunload", warn);
    return () => window.removeEventListener("beforeunload", warn);
  }, [recording]);

  // Opened again: this window is used, with what it already shares, so that isn't asked again.
  useEffect(() => (window as any).aerogel?.onLaunch((launch: { argv?: string[] }) => {
    if (busy || recording) return;
    const next = purpose(launch);
    setPurpose(next);
    if (!next.straightToStill || !stream) return;
    discard();
    setRegion(null);
    void attempt(() => shoot(stream));
  }), [busy, recording, stream, still, settings]);

  /** One dialog at a time, with what goes wrong shown. */
  async function attempt(step: () => Promise<void>) {
    setBusy(true);
    setNotice(null);
    try {
      await step();
    } catch (err) {
      const { name, message } = err as Error;
      // The picker was closed.
      if (name !== "NotAllowedError" && name !== "AbortError") setNotice({ text: message || String(err), error: true });
    } finally {
      setBusy(false);
    }
  }

  const choose = () => attempt(async () => {
    const next = await capture();
    stream?.getTracks().forEach((track) => track.stop());
    next.getVideoTracks()[0].addEventListener("ended", () => setStream((now) => (now === next ? null : now)));
    setRegion(null);
    setStream(next);
    if (straightToStill) await shoot(next);
  });

  const start = () => attempt(async () => {
    const file = await temporaryFile();
    const started = await record(stream!, file, region, settings);
    discard();
    setRecording(started);
    const failure = await started.done.then(() => null, (err) => err);
    try {
      // What was recorded before a failure is kept too.
      const path = await saveRecording(await file.getFile(), settings);
      setNotice(failure ? { text: `Stopped early: ${failure.message ?? failure}. Saved ${path}`, error: true } : { text: `Saved ${path}` });
    } finally {
      setRecording(null);
    }
  });

  async function shoot(source: MediaStream) {
    const { delay } = settings;
    if (delay) setNotice({ text: `Taking a still in ${delay} seconds. Bring up what it should show, then come back here.` });
    setStill(await takeStill(source, delay));
    setNotice(null);
  }

  function discard() {
    still?.close();
    setStill(null);
    setNotice(null);
  }

  const copy = () => attempt(async () => {
    await copyStill(still!, region);
    setNotice({ text: "Copied" });
  });

  const save = () => attempt(async () => {
    const path = await saveStill(still!, region);
    discard();
    setNotice({ text: `Saved ${path}` });
  });

  const shown = still ?? size;
  const output = region ? outputSize(region, shown.width, shown.height) : shown;
  const clear = region && (
    <Button id="whole" size="2" {...neutralButton} onClick={() => setRegion(null)}><Crop /> Clear selection</Button>
  );

  return (
    <DesktopTheme layout="column" nativeControls>
      <TitleBar title="Screen Recorder" start={<Circle aria-hidden="true" />} />
      <ControlBar>
        {recording ? (
          <>
            <Button id="stop" size="2" color="red" onClick={recording.stop}><Square /> Stop</Button>
            <Elapsed />
          </>
        ) : still ? (
          <>
            {stream && (
              <Button id="record" size="2" color="red" disabled={busy} onClick={start}>
                <Circle /> {region ? "Record this part" : "Record"}
              </Button>
            )}
            <Button id="save" size="2" disabled={busy} onClick={save}><Save /> Save screenshot</Button>
            <Button id="copy" size="2" disabled={busy} onClick={copy}><Copy /> Copy</Button>
            <Button id="discard" size="2" {...neutralButton} disabled={busy} onClick={discard}><X /> Discard</Button>
            {clear}
          </>
        ) : (
          <>
            {stream && (
              <>
                <Button id="record" size="2" color="red" disabled={busy} onClick={start}><Circle /> Record</Button>
                <Button id="screenshot" size="2" disabled={busy} onClick={() => attempt(() => shoot(stream))}><Camera /> Screenshot</Button>
              </>
            )}
            <Button id="choose" size="2" autoFocus {...(stream ? neutralButton : {})} disabled={busy} onClick={choose}>
              <MonitorUp /> {stream ? "Change source…" : "Choose screen or window…"}
            </Button>
            {clear}
            <Format settings={settings} onChange={setSettings} />
          </>
        )}
        {(stream || still) && <Text id="size" size="1" color="gray">{output.width} × {output.height}</Text>}
      </ControlBar>
      {notice && <Notice role="status" color={notice.error ? "red" : undefined} m="3">{notice.text}</Notice>}
      <main className={cx(styles.stage, behind)}>
        {stream || still ? (
          <Picture locked={!!recording} region={region} onRegion={setRegion} size={shown}>
            {still ? <Still image={still} /> : <Live stream={stream!} paused={!!recording} onSize={setSize} />}
          </Picture>
        ) : (
          <Flex direction="column" align="center" gap="2">
            <Backdrop opacity={0.8}><LightRays raysColor="#a4b5ff" /></Backdrop>
            <Text size="3">{recordArea ? "Record a part of" : straightToStill ? "Take a screenshot of" : "Record or screenshot"} the desktop or a window.</Text>
            <Text size="2" color="gray">After choosing one, drag over it to capture only a part.</Text>
          </Flex>
        )}
      </main>
    </DesktopTheme>
  );
}
