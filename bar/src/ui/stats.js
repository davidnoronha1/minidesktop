// The hover panels for CPU, memory and VRAM: two minutes of one of them, with the largest
// groups of processes.

import { html, useEffect, useState } from "./ui/index.js";
import { signal } from "./ui/signals.js";
import { rpc } from "./common.js";

const gib = (bytes) => (bytes >= 1024 ** 3 ? `${(bytes / 1024 ** 3).toFixed(1)} GiB` : `${Math.round(bytes / 1024 ** 2)} MiB`);

const WIDTH = 100;
const HEIGHT = 40;

/** One series on a fixed 0..100% scale, newest at the right edge. Hovering reads a point. */
function Graph({ values, points, seconds, onPick }) {
  const [at, setAt] = useState(null);
  const step = WIDTH / (points - 1);
  const x = (i) => WIDTH - (values.length - 1 - i) * step;
  const y = (v) => HEIGHT - (v / 100) * HEIGHT;
  const line = values.map((v, i) => `${x(i).toFixed(2)},${y(v).toFixed(2)}`).join(" ");
  const pick = (i) => {
    setAt(i);
    onPick(i === null ? null : { value: values[i], ago: Math.round(((values.length - 1 - i) * seconds) / points) });
  };
  return html`
    <svg class="graph" viewBox="0 0 ${WIDTH} ${HEIGHT}" preserveAspectRatio="none"
      onMouseMove=${(e) => {
        const box = e.currentTarget.getBoundingClientRect();
        const fromRight = ((box.right - e.clientX) / box.width) * (points - 1);
        pick(Math.max(0, values.length - 1 - Math.round(fromRight)));
      }}
      onMouseLeave=${() => pick(null)}>
      <line class="grid" x1="0" x2=${WIDTH} y1=${y(50)} y2=${y(50)} />
      ${values.length > 1 && html`
        <polygon class="area" points=${`${x(0)},${HEIGHT} ${line} ${WIDTH},${HEIGHT}`} />
        <polyline class="line" points=${line} />`}
      ${at !== null && html`<line class="cursor" x1=${x(at)} x2=${x(at)} y1="0" y2=${HEIGHT} />`}
    </svg>`;
}

function Card({ kind, title, detail, data, rows, format }) {
  const [picked, setPicked] = useState(null);
  const values = data[kind];
  const now = values.at(-1) ?? 0;
  const max = rows?.[0]?.value ?? 1;
  return html`
    <section class=${kind}>
      <h2>
        ${title}
        <span class="detail">${picked ? `${picked.ago} s ago` : detail}</span>
        <strong>${picked ? picked.value : now}%</strong>
      </h2>
      <${Graph} values=${values} points=${data.points} seconds=${data.seconds} onPick=${setPicked} />
      <ol>${rows === null ? [0, 1, 2, 3, 4].map((i) => html`<li key=${i} class="waiting">…</li>`) : rows.map((row) => html`
        <li key=${row.name} style=${`--share: ${(row.value / max) * 100}%`}>
          <span class="grow name">${row.name}${row.count > 1 && html`<i> ×${row.count}</i>`}</span>
          <span>${format(row.value)}</span>
        </li>`)}</ol>
    </section>`;
}

// Shown until the first answer, so the panel is never blank.
const empty = { cpu: [], mem: [], vram: [], gpu: [], points: 60, seconds: 120, cores: 0, top: null,
  totals: { mem_used: 0, mem_total: 0, vram_used: 0, vram_total: 0 } };

// The last answer, so a panel that opens again is complete on its first frame.
const latest = signal(empty);

/** Also tells md-bar to scan, so it is called as soon as the pointer reaches a readout. */
export async function loadStats() {
  const next = await rpc("/_md/stats").catch(() => null);
  if (next) latest.value = next;
  return next;
}

function useStats() {
  useEffect(() => {
    let timer;
    let stopped = false;
    const load = async () => {
      const next = await loadStats();
      if (stopped) return;
      // A scan is running: its rows will be ready shortly.
      timer = setTimeout(load, next?.pending ? 120 : 2000);
    };
    load();
    return () => { stopped = true; clearTimeout(timer); };
  }, []);
  return latest.value;
}

function cardProps(kind, { totals, top, cores, gpu }) {
  if (kind === "cpu") {
    return { kind: "cpu", title: "CPU", detail: `${cores} threads`, rows: top?.cpu ?? null, format: (v) => `${v.toFixed(1)}%` };
  }
  if (kind === "memory") {
    return { kind: "mem", title: "Memory", detail: `${gib(totals.mem_used)} of ${gib(totals.mem_total)}`, rows: top?.mem ?? null, format: gib };
  }
  const detail = `${gib(totals.vram_used)} of ${gib(totals.vram_total)} · GPU ${gpu.at(-1) ?? 0}%`;
  return { kind: "vram", title: "VRAM", detail, rows: top?.vram ?? null, format: gib };
}

export function Stats({ kind }) {
  const data = useStats();
  return html`<main class="stats"><${Card} ...${cardProps(kind, data)} data=${data} /></main>`;
}
