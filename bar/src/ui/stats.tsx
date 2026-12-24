// The hover panels for CPU, memory and VRAM.

import { useState } from "preact/hooks";
import { state } from "./common";
import styles from "./panel.module.css";

const gib = (bytes: number) =>
  bytes >= 1024 ** 3 ? `${(bytes / 1024 ** 3).toFixed(1)} GiB` : `${Math.round(bytes / 1024 ** 2)} MiB`;

const WIDTH = 100;
const HEIGHT = 40;

function Graph({ values, points, seconds, onPick }: any) {
  const [at, setAt] = useState<number | null>(null);
  const step = WIDTH / (points - 1);
  const x = (i: number) => WIDTH - (values.length - 1 - i) * step;
  const y = (v: number) => HEIGHT - (v / 100) * HEIGHT;
  const line = values.map((v: number, i: number) => `${x(i).toFixed(2)},${y(v).toFixed(2)}`).join(" ");
  const pick = (i: number | null) => {
    setAt(i);
    onPick(i === null ? null : { value: values[i], ago: Math.round(((values.length - 1 - i) * seconds) / points) });
  };
  return (
    <svg
      class={styles.graph}
      viewBox={`0 0 ${WIDTH} ${HEIGHT}`}
      preserveAspectRatio="none"
      onMouseMove={(e) => {
        const box = e.currentTarget.getBoundingClientRect();
        const fromRight = ((box.right - e.clientX) / box.width) * (points - 1);
        pick(Math.max(0, values.length - 1 - Math.round(fromRight)));
      }}
      onMouseLeave={() => pick(null)}
    >
      <line class={styles.grid} x1="0" x2={WIDTH} y1={y(50)} y2={y(50)} />
      {values.length > 1 && (
        <>
          <polygon class={styles.area} points={`${x(0)},${HEIGHT} ${line} ${WIDTH},${HEIGHT}`} />
          <polyline class={styles.line} points={line} />
        </>
      )}
      {at !== null && <line class={styles.cursor} x1={x(at)} x2={x(at)} y1="0" y2={HEIGHT} />}
    </svg>
  );
}

function Card({ kind, title, detail, data, rows, format }: any) {
  const [picked, setPicked] = useState<{ value: number; ago: number } | null>(null);
  const values = data[kind];
  const now = values.at(-1) ?? 0;
  const max = rows?.[0]?.value ?? 1;
  return (
    <section class={styles[kind]}>
      <h2>
        {title}
        <span class={styles.detail}>{picked ? `${picked.ago} s ago` : detail}</span>
        <strong>{picked ? picked.value : now}%</strong>
      </h2>
      <Graph values={values} points={data.points} seconds={data.seconds} onPick={setPicked} />
      <ol>
        {rows === null
          ? [0, 1, 2, 3, 4].map((i) => (
              <li key={i} class={styles.waiting}>
                …
              </li>
            ))
          : rows.map((row: any) => (
              <li key={row.name} style={`--share: ${(row.value / max) * 100}%`}>
                <span class={`${styles.grow} ${styles.name}`}>
                  {row.name}
                  {row.count > 1 && <i> ×{row.count}</i>}
                </span>
                <span>{format(row.value)}</span>
              </li>
            ))}
      </ol>
    </section>
  );
}

const empty = {
  cpu: [],
  mem: [],
  vram: [],
  gpu: [],
  points: 60,
  seconds: 120,
  cores: 0,
  top: null,
  totals: { mem_used: 0, mem_total: 0, vram_used: 0, vram_total: 0 },
};

function cardProps(kind: string, { totals, top, cores, gpu }: any) {
  if (kind === "cpu") {
    return {
      kind: "cpu",
      title: "CPU",
      detail: `${cores} threads`,
      rows: top?.cpu ?? null,
      format: (v: number) => `${v.toFixed(1)}%`,
    };
  }
  if (kind === "memory") {
    return {
      kind: "mem",
      title: "Memory",
      detail: `${gib(totals.mem_used)} of ${gib(totals.mem_total)}`,
      rows: top?.mem ?? null,
      format: gib,
    };
  }
  const detail = `${gib(totals.vram_used)} of ${gib(totals.vram_total)} · GPU ${gpu.at(-1) ?? 0}%`;
  return { kind: "vram", title: "VRAM", detail, rows: top?.vram ?? null, format: gib };
}

export function Stats({ kind }: { kind: string }) {
  const data = state.activity.value ?? empty;
  return (
    <main class={styles.stats}>
      <Card {...cardProps(kind, data)} data={data} />
    </main>
  );
}
