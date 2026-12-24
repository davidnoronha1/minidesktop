import { IconButton, RadioGroup, Slider, Text } from "@radix-ui/themes";
import { Mic, MicOff } from "lucide-preact";
import { command, state } from "../common";
import { VolumeIcon } from "../icons";
import { Empty, Panel, Section, useSlider } from "./Panel";
import styles from "./Audio.module.css";

const decibels = (percent: number) => 60 * Math.log10(percent / 100);
const FLOOR_DB = -60;

function VolumeCurve({ value, max, onChange }: any) {
  const [at, slider] = useSlider(value, 0, max, onChange);
  const top = decibels(max);
  const depth = (percent: number) => (top - Math.max(FLOOR_DB, decibels(percent))) / (top - FLOOR_DB);
  const points = [...Array(61).keys()].map((i) => (i * max) / 60);
  const path = (upTo: number) =>
    [...points.filter((p) => p < upTo), upTo]
      .map((p, i) => `${i ? "L" : "M"}${(p / max) * 100} ${depth(p) * 100}`)
      .join(" ");
  const db = at === 0 ? "-∞" : `${decibels(at) > 0.05 ? "+" : ""}${decibels(at).toFixed(1)}`;
  return (
    <>
      <div class={styles.curve}>
        <svg viewBox="0 0 100 100" preserveAspectRatio="none">
          <line class={styles.unity} x1="0" x2="100" y1={depth(100) * 100} y2={depth(100) * 100} />
          <path class={styles.rest} d={path(max)} />
          <path class={styles.done} d={path(at)} />
        </svg>
        <i style={`left: ${(at / max) * 100}%; top: ${depth(at) * 100}%`} />
        <Slider className={styles.slider} {...slider} />
      </div>
      <Text size="1" color="gray" align="right">
        {at}% · {db} dB
      </Text>
    </>
  );
}

function Devices({ title, direction, devices }: any) {
  const current = devices.find((d: any) => d.default) ?? devices[0];
  if (!current) {
    return (
      <Section title={title}>
        <Empty>No device.</Empty>
      </Section>
    );
  }
  const { name, volume, muted } = current;
  const mute = (
    <IconButton
      size="1"
      variant="soft"
      color={muted ? "red" : "gray"}
      title="Mute"
      aria-pressed={muted}
      onClick={() => command("mute", { direction, name })}
    >
      {direction === "output" ? <VolumeIcon device={current} /> : muted ? <MicOff /> : <Mic />}
    </IconButton>
  );
  return (
    <Section title={title} action={mute}>
      <VolumeCurve
        key={name}
        value={volume}
        max={Math.min(160, Math.max(150, volume))}
        onChange={(percent: number) => command("volume", { direction, name, percent })}
      />
      <RadioGroup.Root
        value={current.default ? name : ""}
        onValueChange={(name) => command("default_device", { direction, name })}
      >
        {devices.map((d: any) => (
          <RadioGroup.Item key={d.name} value={d.name}>
            {d.label}
          </RadioGroup.Item>
        ))}
      </RadioGroup.Root>
    </Section>
  );
}

export function Audio() {
  const audio = state.audio.value;
  if (!audio) return <Panel title="Sound">{audio === null && <Empty>No audio server.</Empty>}</Panel>;
  return (
    <Panel title="Sound">
      <Devices title="Output" direction="output" devices={audio.outputs} />
      <Devices title="Input" direction="input" devices={audio.inputs} />
    </Panel>
  );
}
