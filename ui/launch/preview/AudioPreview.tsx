import { Pause, Play, Volume2, VolumeX } from "lucide-preact";
import { useEffect, useRef, useState } from "preact/hooks";
import { formatDuration as fmtTime } from "../../format";
import { type PreviewHeaderInfo, PreviewShell } from "./PreviewHeader";
import styles from "./preview.module.css";

interface Props {
  url: string;
  mime: string;
  header: PreviewHeaderInfo;
}

export function AudioPreview({ url, mime, header }: Props) {
  const audioRef = useRef<HTMLAudioElement>(null);
  const canvasRef = useRef<HTMLCanvasElement>(null);
  const ctxRef = useRef<AudioContext | null>(null);
  const analyserRef = useRef<AnalyserNode | null>(null);
  const peaksRef = useRef<Float32Array | null>(null);
  const rafRef = useRef(0);

  const [playing, setPlaying] = useState(false);
  const [muted, setMuted] = useState(false);
  const [time, setTime] = useState(0);
  const [duration, setDuration] = useState(0);
  const [mode, setMode] = useState<"bars" | "wave">("bars");
  const [error, setError] = useState("");
  const modeRef = useRef(mode);
  modeRef.current = mode;

  // Reset UI state when URL changes.
  useEffect(() => {
    setPlaying(false);
    setTime(0);
    setDuration(0);
    setError("");
  }, [url]);

  // Draw loop for the real-time spectrum bars / oscilloscope waveform.
  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    const g = canvas.getContext("2d");
    if (!g) return;

    const reduceMotion = window.matchMedia?.("(prefers-reduced-motion: reduce)").matches;
    const freqData = new Uint8Array(128);
    const waveData = new Uint8Array(256);

    const draw = () => {
      const rect = canvas.getBoundingClientRect();
      const dpr = Math.min(window.devicePixelRatio || 1, 2);
      const w = Math.max(1, Math.round(rect.width * dpr));
      const h = Math.max(1, Math.round(rect.height * dpr));
      if (canvas.width !== w || canvas.height !== h) {
        canvas.width = w;
        canvas.height = h;
      }

      g.clearRect(0, 0, w, h);

      const analyser = analyserRef.current;
      const isPlaying = !!(audioRef.current && !audioRef.current.paused);

      // Subtle center baseline
      g.strokeStyle = "rgba(164, 181, 255, 0.16)";
      g.lineWidth = dpr;
      g.beginPath();
      g.moveTo(0, h / 2);
      g.lineTo(w, h / 2);
      g.stroke();

      if (modeRef.current === "bars") {
        const bars = 56;
        if (!peaksRef.current || peaksRef.current.length !== bars) {
          peaksRef.current = new Float32Array(bars);
        }
        const peaks = peaksRef.current;
        if (analyser && isPlaying) analyser.getByteFrequencyData(freqData);
        const gap = 3 * dpr;
        const padX = 16 * dpr;
        const barW = Math.max(2 * dpr, (w - padX * 2 - gap * (bars - 1)) / bars);
        const maxH = h * 0.42;
        const midY = h / 2;

        for (let i = 0; i < bars; i++) {
          let level = 0.04;
          if (analyser && isPlaying) {
            const idx = Math.min(95, Math.floor((i / bars) * 96));
            const nextIdx = Math.min(96, Math.floor(((i + 1) / bars) * 96) + 1);
            let sum = 0;
            for (let k = idx; k < nextIdx; k++) sum += freqData[k];
            level = Math.max(0.04, sum / Math.max(1, nextIdx - idx) / 255);
          } else if (!reduceMotion) {
            const t = performance.now() / 900;
            level = 0.045 + 0.025 * Math.sin(t + i * 0.35);
          }

          if (level > peaks[i]) peaks[i] = level;
          else peaks[i] = Math.max(level, peaks[i] - 0.008);

          const bh = level * maxH;
          const x = padX + i * (barW + gap);
          const grad = g.createLinearGradient(0, midY - bh, 0, midY + bh);
          grad.addColorStop(0, "#a4b5ff");
          grad.addColorStop(0.5, "#6c82f0");
          grad.addColorStop(1, "#a4b5ff");
          g.fillStyle = grad;
          g.beginPath();
          g.roundRect(x, midY - bh, barW, bh * 2, barW / 2);
          g.fill();

          if (analyser && isPlaying && peaks[i] > 0.08) {
            const py = peaks[i] * maxH;
            g.fillStyle = "rgba(239, 239, 247, 0.72)";
            g.fillRect(x, midY - py - 2 * dpr, barW, 2 * dpr);
          }
        }
      } else {
        if (analyser && isPlaying) analyser.getByteTimeDomainData(waveData);
        g.strokeStyle = "#a4b5ff";
        g.lineWidth = 2 * dpr;
        g.beginPath();
        const midY = h / 2;
        const amp = h * 0.36;
        const count = waveData.length;
        for (let i = 0; i < count; i++) {
          const x = (i / (count - 1)) * w;
          let v = 0;
          if (analyser && isPlaying) {
            v = (waveData[i] - 128) / 128;
          } else if (!reduceMotion) {
            const t = performance.now() / 700;
            v = 0.04 * Math.sin(t + i * 0.14);
          }
          const y = midY + v * amp;
          if (i === 0) g.moveTo(x, y);
          else g.lineTo(x, y);
        }
        g.stroke();
      }

      if (!reduceMotion || isPlaying) {
        rafRef.current = requestAnimationFrame(draw);
      }
    };

    rafRef.current = requestAnimationFrame(draw);
    return () => cancelAnimationFrame(rafRef.current);
  }, [url, playing, mode]);

  // Clean up AudioContext on unmount.
  useEffect(() => {
    return () => {
      cancelAnimationFrame(rafRef.current);
      if (ctxRef.current) {
        ctxRef.current.close().catch(() => {});
        ctxRef.current = null;
        analyserRef.current = null;
      }
    };
  }, []);

  function ensureAudioGraph() {
    const el = audioRef.current;
    if (!el || ctxRef.current) return;
    const AudioCtx = window.AudioContext || (window as unknown as { webkitAudioContext: typeof AudioContext }).webkitAudioContext;
    if (!AudioCtx) return;
    const ctx = new AudioCtx();
    const analyser = ctx.createAnalyser();
    analyser.fftSize = 256;
    analyser.smoothingTimeConstant = 0.78;
    const source = ctx.createMediaElementSource(el);
    source.connect(analyser);
    analyser.connect(ctx.destination);
    ctxRef.current = ctx;
    analyserRef.current = analyser;
  }

  async function togglePlay() {
    const el = audioRef.current;
    if (!el) return;
    try {
      ensureAudioGraph();
      if (ctxRef.current?.state === "suspended") {
        await ctxRef.current.resume();
      }
      if (el.paused) {
        await el.play();
        setPlaying(true);
      } else {
        el.pause();
        setPlaying(false);
      }
    } catch (e) {
      setError((e as Error).message || "Playback failed");
    }
  }

  function seek(next: number) {
    const el = audioRef.current;
    if (!el || !Number.isFinite(duration) || duration <= 0) return;
    el.currentTime = next;
    setTime(next);
  }

  function toggleMute() {
    const el = audioRef.current;
    if (!el) return;
    el.muted = !el.muted;
    setMuted(el.muted);
  }

  const controls = (
    <div class={styles.segmented}>
      <button type="button" class={styles.segBtn} aria-pressed={mode === "bars"} onClick={() => setMode("bars")}>
        Bars
      </button>
      <button type="button" class={styles.segBtn} aria-pressed={mode === "wave"} onClick={() => setMode("wave")}>
        Wave
      </button>
    </div>
  );

  return (
    <PreviewShell
      header={header}
      metaExtra={duration > 0 ? [fmtTime(duration)] : undefined}
      controls={controls}
    >
      <div class={styles.audioWrap}>
        <audio
          ref={audioRef}
          src={url}
          preload="metadata"
          onLoadedMetadata={(e) => setDuration(e.currentTarget.duration || 0)}
          onTimeUpdate={(e) => setTime(e.currentTarget.currentTime)}
          onPlay={() => setPlaying(true)}
          onPause={() => setPlaying(false)}
          onEnded={() => setPlaying(false)}
          onError={() => setError(`Could not decode audio (${mime || "unknown format"}). Press Enter to open externally.`)}
        />
        <div class={styles.visualizerBox}>
          <canvas ref={canvasRef} class={styles.visualizerCanvas} />
        </div>

        <div class={styles.audioControls}>
          <button
            type="button"
            class={styles.playBtn}
            aria-label={playing ? "Pause" : "Play"}
            onClick={() => void togglePlay()}
          >
            {playing ? <Pause size={15} /> : <Play size={15} />}
          </button>

          <div class={styles.seekWrap}>
            <input
              type="range"
              min={0}
              max={duration || 0}
              step={0.05}
              value={Math.min(time, duration || 0)}
              class={styles.seekSlider}
              aria-label="Seek"
              onInput={(e) => seek(Number(e.currentTarget.value))}
            />
            <div class={styles.timeRow}>
              <span>{fmtTime(time)}</span>
              <span>{fmtTime(duration)}</span>
            </div>
          </div>

          <button
            type="button"
            class={styles.toolBtn}
            aria-label={muted ? "Unmute" : "Mute"}
            onClick={toggleMute}
          >
            {muted ? <VolumeX size={14} /> : <Volume2 size={14} />}
          </button>
        </div>

        {error && <div class={styles.center} style={{ flex: "none", padding: 0 }}>{error}</div>}
      </div>
    </PreviewShell>
  );
}
