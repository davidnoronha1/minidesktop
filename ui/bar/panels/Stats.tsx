// The hover panels for CPU, memory and VRAM.

import { Flex, Heading, Text } from "@radix-ui/themes";
import { useState } from "preact/hooks";
import { state } from "../../../bar/src/common";
import { Processor } from "./Processor";
import styles from "./Stats.module.css";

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
const activity = () => state.activity.value ?? empty;

function Row({ row, share, format }: any) {
  return (
    <Flex className={styles.row} justify="between" gap="2" px="2" style={{ "--share": share } as any}>
      <Text size="1" truncate>
        {row.name}
        {row.count > 1 && <Text color="gray"> ×{row.count}</Text>}
      </Text>
      <Text size="1">{format(row.value)}</Text>
    </Flex>
  );
}

function Card({ kind, title, color, detail, format }: any) {
  const [picked, setPicked] = useState<{ value: number; ago: number } | null>(null);
  const { [kind]: values, top, points, seconds } = activity();
  const rows = top?.[kind] ?? [];
  return (
    <Flex direction="column" gap="2" p="3" data-accent-color={color}>
      <Flex align="baseline" gap="2">
        <Heading size="2">{title}</Heading>
        <Text size="1" color="gray" style={{ flex: 1 }}>
          {picked ? `${picked.ago} s ago` : detail}
        </Text>
        <Text size="2">{picked ? picked.value : (values.at(-1) ?? 0)}%</Text>
      </Flex>
      <Graph values={values} points={points} seconds={seconds} onPick={setPicked} />
      <Flex direction="column" gap="1" className={styles.top}>
        {rows.map((row: any) => (
          <Row key={row.name} row={row} share={`${(row.value / rows[0].value) * 100}%`} format={format} />
        ))}
      </Flex>
    </Flex>
  );
}

export function Cpu({ expanded }: { expanded?: boolean }) {
  const percent = (v: number) => `${v.toFixed(1)}%`;
  return (
    <>
      <Card kind="cpu" title="CPU" color="blue" detail={`${activity().cores} threads`} format={percent} />
      {expanded && <Processor />}
    </>
  );
}

export function Memory() {
  const { mem_used, mem_total } = activity().totals;
  return <Card kind="mem" title="Memory" color="green" detail={`${gib(mem_used)} of ${gib(mem_total)}`} format={gib} />;
}

export function Vram() {
  const { gpu, totals } = activity();
  const detail = `${gib(totals.vram_used)} of ${gib(totals.vram_total)} · GPU ${gpu.at(-1) ?? 0}%`;
  return <Card kind="vram" title="VRAM" color="purple" detail={detail} format={gib} />;
}
