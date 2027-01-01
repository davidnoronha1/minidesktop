import { Flex, IconButton, RadioGroup, Slider, Text } from "@radix-ui/themes";
import { AudioLines, Mic, MicOff } from "lucide-preact";
import type { ComponentChildren } from "preact";
import { useEffect, useState } from "preact/hooks";
import { ask, call, state } from "../../../bar/src/common";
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
/** As launch/chromium-tabs lists them. */
type TabSound = {
  id: number;
  title: string;
  icon: string;
  muted: boolean;
  volume: number;
  adjustable: boolean;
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

function PlaybackVolume({ volume, max, writable, label, onChange }: {
  volume: number;
  max: number;
  writable: boolean;
  label: string;
  onChange: (percent: number) => void;
}) {
  const [at, slider] = useSlider(volume, 0, max, onChange);
  return (
    <Flex className={styles.playbackLevel} align="center" gap="2">
      <input
        class={styles.playbackSlider}
        type="range"
        aria-label={`Volume for ${label}`}
        aria-valuetext={`${at}%`}
        disabled={!writable}
        min={0}
        max={max}
        value={Math.min(at, max)}
        style={`--played: ${(Math.min(at, max) / max) * 100}%`}
        onInput={(event) => slider.onValueChange?.([event.currentTarget.valueAsNumber])}
        onChange={(event) => slider.onValueCommit?.([event.currentTarget.valueAsNumber])}
      />
      <Text className={styles.playbackPercent} size="1" color="gray" align="right">{at}%</Text>
    </Flex>
  );
}

/** Something playing: its name and mute button, with its volume below. */
function Playback({ name, detail, icon, muted, volume, onMute, children }: {
  name: string;
  detail?: string | null;
  icon: string | null;
  muted: boolean;
  volume: number;
  onMute: () => void;
  children: ComponentChildren;
}) {
  const label = detail ? `${name} · ${detail}` : name;
  return (
    <div class={styles.playback} data-muted={muted || undefined}>
      <span class={styles.identityIcon} aria-hidden="true">
        {icon ? <img src={icon} alt="" /> : <AudioLines />}
      </span>
      <div class={styles.playbackTitle}>
        <Text as="div" size="2" weight="medium" truncate title={name}>{name}</Text>
        {detail && <Text as="div" size="1" color="gray" truncate title={detail}>{detail}</Text>}
      </div>
      <IconButton
        size="1"
        variant="ghost"
        color={muted ? "red" : "gray"}
        title={`${muted ? "Unmute" : "Mute"} ${label}`}
        aria-label={`Mute ${label}`}
        aria-pressed={muted}
        onClick={onMute}
      >
        <VolumeIcon device={{ muted, volume }} />
      </IconButton>
      {children}
    </div>
  );
}

function Applications({ streams }: { streams: PlaybackStream[] }) {
  return (
    <Section title="Applications">
      {streams.length === 0 && <Empty>No applications playing audio.</Empty>}
      {streams.map(({ index, label, media, icon, muted, volume, volume_writable }) => (
        <Playback
          key={index}
          name={label}
          detail={media}
          icon={icon}
          muted={muted}
          volume={volume ?? 100}
          onMute={() => call("sysinfo.playback_mute", index)}
        >
          {volume !== null && (
            <PlaybackVolume
              volume={volume}
              max={150}
              writable={volume_writable}
              label={media ? `${label} · ${media}` : label}
              onChange={(percent) => call("sysinfo.playback_volume", { index, percent })}
            />
          )}
        </Playback>
      ))}
    </Section>
  );
}

/** Chromium's tabs with sound, if it has launch/chromium-tabs. */
function BrowserTabs() {
  const [tabs, setTabs] = useState<TabSound[]>([]);
  useEffect(() => {
    let timer = 0;
    let open = true;
    const refresh = async () => {
      const list = await ask<TabSound[]>("tab_audio.list");
      if (!open) return;
      setTabs(list ?? []);
      timer = window.setTimeout(refresh, 500);
    };
    void refresh();
    return () => {
      open = false;
      clearTimeout(timer);
    };
  }, []);
  // Shown at once, before the extension reports it back.
  const change = (id: number, changed: Partial<TabSound>) =>
    setTabs((list) => list.map((tab) => (tab.id === id ? { ...tab, ...changed } : tab)));

  if (!tabs.length) return null;
  return (
    <Section title="Browser tabs">
      {tabs.map(({ id, title, icon, muted, volume, adjustable }) => (
        <Playback
          key={id}
          name={title}
          detail={adjustable ? null : "Can only be muted"}
          icon={icon.startsWith("data:image/") ? icon : null}
          muted={muted}
          volume={volume}
          onMute={() => {
            change(id, { muted: !muted });
            call("tab_audio.mute", { id, muted: !muted });
          }}
        >
          {adjustable && (
            <PlaybackVolume
              volume={volume}
              max={100}
              writable
              label={title}
              onChange={(percent) => {
                change(id, { volume: percent });
                call("tab_audio.volume", { id, percent });
              }}
            />
          )}
        </Playback>
      ))}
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
      <BrowserTabs />
      <Devices title="Input" direction="input" devices={audio.inputs} />
    </Panel>
  );
}
