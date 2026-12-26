import { useLayoutEffect, useRef, useState } from "preact/hooks";
import styles from "./DinoRun.module.css";

const jumpDuration = 0.62;
const dinoX = 64;
let best = 0;

function landscape(ctx: CanvasRenderingContext2D, distance: number, dim: string, muted: string) {
  const width = ctx.canvas.width;
  ctx.fillStyle = dim;
  for (let x = 180 - Math.floor(distance / 6) % 370; x < width - 150; x += 370) {
    // Stepped cloud outline and two distant stars.
    ctx.fillRect(x, 10, 30, 1);
    ctx.fillRect(x + 2, 8, 6, 1);
    ctx.fillRect(x + 7, 6, 4, 2);
    ctx.fillRect(x + 11, 4, 9, 1);
    ctx.fillRect(x + 20, 6, 3, 2);
    ctx.fillRect(x + 23, 8, 5, 1);
    if (x + 94 >= width - 150) break;
    ctx.fillRect(x + 94, 6, 1, 3);
    ctx.fillRect(x + 93, 7, 3, 1);
    if (x + 170 < width - 150) ctx.fillRect(x + 170, 12, 2, 1);
  }
  ctx.fillStyle = muted;
  ctx.fillRect(0, 30, width, 1);
  for (let x = -Math.floor(distance) % 97; x < width; x += 97) {
    ctx.fillRect(x, 32, 4, 1);
    ctx.fillRect(x + 17, 29, 3, 1);
    ctx.fillRect(x + 42, 33, 2, 1);
    ctx.fillRect(x + 71, 32, 6, 1);
  }
}

export function DinoRun({ onClose }: { onClose: () => void }) {
  const [phase, setPhase] = useState<"ready" | "running" | "over">("ready");
  const [score, setScore] = useState(0);
  const canvas = useRef<HTMLCanvasElement>(null);
  const dino = useRef<SVGSVGElement>(null);
  const jump = useRef(jumpDuration);

  function play() {
    if (phase !== "running") {
      jump.current = jumpDuration;
      setScore(0);
      setPhase("running");
    } else if (jump.current >= jumpDuration) {
      jump.current = 0;
    }
  }

  useLayoutEffect(() => {
    function keydown(e: KeyboardEvent) {
      if (e.key === "Escape") onClose();
      else if (e.key === " " || e.key === "ArrowUp") {
        e.preventDefault();
        if (!e.repeat) play();
      }
    }
    window.addEventListener("keydown", keydown);
    return () => window.removeEventListener("keydown", keydown);
  }, [phase, onClose]);

  useLayoutEffect(() => {
    if (phase === "over") return;
    const el = canvas.current!;
    const ctx = el.getContext("2d")!;
    const css = getComputedStyle(el);
    const dim = css.getPropertyValue("--bar-dim");
    const muted = css.getPropertyValue("--bar-muted");
    const text = css.color;
    const cacti: number[] = [dinoX + 530];
    let points = 0;
    let distance = 0;
    let last = performance.now();
    let frame: number;

    function draw() {
      ctx.clearRect(0, 0, el.width, 34);
      landscape(ctx, distance, dim, muted);
      ctx.fillStyle = text;
      while (cacti.at(-1)! < distance + el.width) {
        cacti.push(cacti.at(-1)! + 425 + Math.random() * 215);
      }
      for (const position of cacti) {
        const x = Math.round(position - distance);
        if (phase === "ready" && Math.abs(x - el.width / 2) < 170) continue;
        ctx.fillRect(x + 5, 19, 3, 11);
        ctx.fillRect(x, 21, 2, 5);
        ctx.fillRect(x + 1, 25, 5, 2);
        ctx.fillRect(x + 11, 20, 2, 4);
        ctx.fillRect(x + 8, 23, 4, 2);
      }
    }

    function tick(now: number) {
      // Limit movement after a stall so a cactus can't skip over the player.
      const dt = Math.min(0.04, (now - last) / 1000);
      last = now;
      const step = dt * Math.min(510, 290 + points * 15);
      distance += step;
      jump.current += dt;
      const t = Math.min(1, jump.current / jumpDuration);
      const height = 60 * t * (1 - t);
      dino.current!.style.transform = `translateY(${-Math.round(height)}px)`;
      draw();

      const x = cacti[0] - distance;
      if (x < dinoX + 21 && x + 12 > dinoX + 6 && height < 10) {
        best = Math.max(best, points);
        setPhase("over");
        return;
      }
      if (x < dinoX - 12 && x + step >= dinoX - 12) setScore(++points);
      if (x < -14) cacti.shift();
      frame = requestAnimationFrame(tick);
    }

    const observer = new ResizeObserver(() => {
      el.width = el.clientWidth;
      draw();
    });
    observer.observe(el);
    if (phase === "running") frame = requestAnimationFrame(tick);
    return () => {
      observer.disconnect();
      cancelAnimationFrame(frame);
    };
  }, [phase]);

  return (
    <button class={styles.game} onClick={play} onContextMenu={(e) => {
      e.preventDefault();
      onClose();
    }} aria-label="Dino Run · Click or Space to jump · Escape or right-click to exit">
      <canvas ref={canvas} height="34" />
      <svg ref={dino} class={styles.dino} style={{ left: dinoX }} width="24" height="14" viewBox="0 0 24 14">
        <path fill="var(--bar-vram)" d="M5 7V4h3V2h3v3h1V1h3v6z" />
        <path fill="currentColor" d="M0 5h3v2h4V5h8V2h2V0h5v2h2v5h-6v3h-2v2H7v-2H4V9H2V7H0z" />
        <path fill="var(--bar-bg)" d="M19 2h2v2h-2z" />
        <path fill="#b5f6d8" d="M9 9h7v2H9z" />
        <path class={phase === "running" ? styles.feet : ""} fill="currentColor" d="M7 11h3v3H7zm7 0h3v3h-3z" />
      </svg>
      {phase !== "running" && (
        <span class={styles.message}>
          <small>{phase === "ready" ? "Dino Run" : "Game over"}</small>
          Click or Space to {phase === "ready" ? "start" : "retry"}
          <small> · Esc to exit</small>
        </span>
      )}
      <span class={styles.score}>
        <small>HI {String(Math.max(best, score)).padStart(5, "0")}</small>
        {String(score).padStart(5, "0")}
      </span>
    </button>
  );
}
