import { Flex, IconButton, RadioGroup, Slider, Text } from "@radix-ui/themes";
import { AudioLines, Mic, MicOff } from "lucide-preact";
import { call, state } from "../../../bar/src/common";
import { VolumeIcon } from "../icons";
import { Empty, Panel, Section, useSlider } from "./Panel";
import styles from "./Audio.module.css";

type Direction = "output" | "input";
type AudioDevice = {
  name: string;
  label: string;
  volume: number;
  muted: boolean;
  default: boolean;
  headphone: boolean;
};
type PlaybackStream = {
  index: number;
  label: string;
  media: string | null;
  icon: string | null;
  volume: number | null;
  muted: boolean;
  volume_writable: boolean;
};

const decibels = (percent: number) => 60 * Math.log10(percent / 100);
const FLOOR_DB = -60;

function VolumeCurve({ value, max, onChange }: {
  value: number;
  max: number;
  onChange: (percent: number) => void;
}) {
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
        <svg viewBox="0 0 100 100" preserveAspectRatio="none" aria-hidden="true">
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

function Devices({ title, direction, devices }: { title: string; direction: Direction; devices: AudioDevice[] }) {
  const current = devices.find((device) => device.default) ?? devices[0];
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
      onClick={() => call("sysinfo.mute", { direction, name })}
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
        onChange={(percent) => call("sysinfo.volume", { direction, name, percent })}
      />
      <RadioGroup.Root
        value={current.default ? name : ""}
        onValueChange={(name) => call("sysinfo.default_device", { direction, name })}
      >
        {devices.map((device) => (
          <RadioGroup.Item key={device.name} value={device.name}>
            {device.label}
          </RadioGroup.Item>
        ))}
      </RadioGroup.Root>
    </Section>
  );
}

function PlaybackVolume({ index, volume, writable, label }: {
  index: number;
  volume: number;
  writable: boolean;
  label: string;
}) {
  const [at, slider] = useSlider(volume, 0, 150, (percent) =>
    call("sysinfo.playback_volume", { index, percent }),
  );
  return (
    <Flex className={styles.playbackLevel} align="center" gap="2">
      <input
        class={styles.playbackSlider}
        type="range"
        aria-label={`Volume for ${label}`}
        aria-valuetext={`${at}%`}
        disabled={!writable}
        min={0}
        max={150}
        value={Math.min(at, 150)}
        style={`--played: ${(Math.min(at, 150) / 150) * 100}%`}
        onInput={(event) => slider.onValueChange?.([event.currentTarget.valueAsNumber])}
        onChange={(event) => slider.onValueCommit?.([event.currentTarget.valueAsNumber])}
      />
      <Text className={styles.playbackPercent} size="1" color="gray" align="right">{at}%</Text>
    </Flex>
  );
}

function Applications({ streams }: { streams: PlaybackStream[] }) {
  return (
    <Section title="Applications">
      {streams.length === 0 && <Empty>No applications playing audio.</Empty>}
      {streams.map((stream) => {
        const label = stream.media ? `${stream.label} · ${stream.media}` : stream.label;
        return (
          <div class={styles.playback} key={stream.index} data-muted={stream.muted || undefined}>
            <span class={styles.identityIcon} aria-hidden="true">
              {stream.icon ? <img src={stream.icon} alt="" /> : <AudioLines />}
            </span>
            <div class={styles.playbackTitle}>
              <Text as="div" size="2" weight="medium" truncate title={stream.label}>{stream.label}</Text>
              {stream.media && <Text as="div" size="1" color="gray" truncate title={stream.media}>{stream.media}</Text>}
            </div>
            <IconButton
              size="1"
              variant="ghost"
              color={stream.muted ? "red" : "gray"}
              title={`${stream.muted ? "Unmute" : "Mute"} ${label}`}
              aria-label={`Mute ${label}`}
              aria-pressed={stream.muted}
              onClick={() => call("sysinfo.playback_mute", stream.index)}
            >
              <VolumeIcon device={{ muted: stream.muted, volume: stream.volume ?? 100 }} />
            </IconButton>
            {stream.volume !== null && (
              <PlaybackVolume index={stream.index} volume={stream.volume} writable={stream.volume_writable} label={label} />
            )}
          </div>
        );
      })}
    </Section>
  );
}

export function Audio() {
  const audio = state.audio.value;
  if (!audio) return <Panel title="Sound">{audio === null && <Empty>No audio server.</Empty>}</Panel>;
  return (
    <Panel title="Sound">
      <Devices title="Output" direction="output" devices={audio.outputs} />
      <Applications streams={audio.playback ?? []} />
      <Devices title="Input" direction="input" devices={audio.inputs} />
    </Panel>
  );
}
