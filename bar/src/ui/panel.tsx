// The contents of the popout panels, rendered inside the bar's page (see popout.ts).

import { useLayoutEffect, useRef, useState } from "preact/hooks";
import {
  batteryIcon,
  batteryLevel,
  command,
  deviceIcon,
  keyboardLevels,
  sendAction,
  state,
  volumeIcon,
} from "./common";
import {
  contentHeight,
  leaving,
  panelEvents,
  placed,
  show,
  shown,
  submenuKey,
  trayItem,
  unfolded,
  visibleEntries,
  widthOf,
} from "./popout";
import { Stats } from "./stats";
import styles from "./panel.module.css";

function useSlider(value: number, min: number, max: number, onChange: (v: number) => void) {
  const [drag, setDrag] = useState<number | null>(null);
  const pending = useRef({ timer: 0, value: 0 });
  const send = (v: number) => {
    pending.current.value = v;
    pending.current.timer ||= window.setTimeout(() => {
      pending.current.timer = 0;
      onChange(pending.current.value);
    }, 60);
  };
  const at = drag ?? value;
  return [
    at,
    {
      type: "range" as const,
      min,
      max,
      value: at,
      onInput: (e: any) => {
        const v = Number(e.currentTarget.value);
        setDrag(v);
        send(v);
      },
      onChange: () => window.setTimeout(() => setDrag(null), 400),
      onWheel: (e: WheelEvent) => {
        e.preventDefault();
        onChange(Math.min(max, Math.max(min, at + (e.deltaY < 0 ? 5 : -5))));
      },
    },
  ] as const;
}

function Slider({ value, min = 0, max = 100, onChange }: any) {
  const [at, input] = useSlider(value, min, max, onChange);
  return <input {...input} style={`--fill: ${((at - min) / (max - min)) * 100}%`} />;
}

const decibels = (percent: number) => 60 * Math.log10(percent / 100);
const FLOOR_DB = -60;

function VolumeCurve({ value, max, onChange }: any) {
  const [at, input] = useSlider(value, 0, max, onChange);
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
        <div class={styles.plot}>
          <svg viewBox="0 0 100 100" preserveAspectRatio="none">
            <line class={styles.unity} x1="0" x2="100" y1={depth(100) * 100} y2={depth(100) * 100} />
            <path class={styles.rest} d={path(max)} />
            <path class={styles.done} d={path(at)} />
          </svg>
          <i style={`left: ${(at / max) * 100}%; top: ${depth(at) * 100}%`} />
        </div>
        <input {...input} />
      </div>
      <output class={styles.reading}>
        {at}% · {db} dB
      </output>
    </>
  );
}

function Panel({ title, action, children }: any) {
  return (
    <>
      <header>
        <h1>{title}</h1>
        {action}
      </header>
      <main>{children}</main>
    </>
  );
}

const Empty = ({ children }: any) => <p class={styles.empty}>{children}</p>;

function Parts({ device }: any) {
  const { left, right, case: box } = device.parts;
  return (
    <li class={styles.parts}>
      {[
        ["Left", left],
        ["Right", right],
        ["Case", box],
      ].map(([label, part]: any) => (
        <span key={label} class={part ? styles.part : `${styles.part} ${styles.absent}`}>
          <span class={styles.sub}>{label}</span>
          {part ? (
            <span class={styles[batteryLevel(part.battery)]}>
              {batteryIcon(part.battery, part.charging)} {part.battery}%
            </span>
          ) : (
            <span>not seen</span>
          )}
        </span>
      ))}
    </li>
  );
}

function BluetoothRow({ device, busy }: any) {
  const { mac, name, icon, paired, connected, battery } = device;
  const working = busy === mac;
  const act = (action: string) => command("bluetooth_device", { action, mac });
  const primary = connected ? "disconnect" : paired ? "connect" : "pair";
  return (
    <>
      <li class={connected ? styles.active : undefined}>
        <span class={styles.glyph}>{deviceIcon(icon)}</span>
        <span class={styles.grow}>
          <span class={styles.name}>{name}</span>
          <span class={styles.sub}>
            {working ? "Working…" : connected ? "Connected" : paired ? "Paired" : "Not paired"}
            {battery !== null && connected && !device.parts && (
              <>
                {" · "}
                <span class={styles[batteryLevel(battery)]}>
                  {batteryIcon(battery)} {battery}%
                </span>
              </>
            )}
          </span>
        </span>
        {paired && !connected && (
          <button class={styles.quiet} title="Forget this device" disabled={Boolean(busy)} onClick={() => act("remove")}>
            {"\ue1e6"}
          </button>
        )}
        <button class={!connected ? styles.primary : undefined} disabled={Boolean(busy)} onClick={() => act(primary)}>
          {primary[0].toUpperCase() + primary.slice(1)}
        </button>
      </li>
      {connected && device.parts && <Parts device={device} />}
    </>
  );
}

function Bluetooth() {
  const bt = state.bluetooth.value;
  if (bt === undefined) return <Panel title="Bluetooth" />;
  if (!bt) {
    return (
      <Panel title="Bluetooth">
        <Empty>No Bluetooth adapter.</Empty>
      </Panel>
    );
  }
  const mine = bt.devices.filter((d: any) => d.paired || d.connected);
  const found = bt.devices.filter((d: any) => !d.paired && !d.connected);
  const rows = (list: any[]) => (
    <ul>
      {list.map((d) => (
        <BluetoothRow key={d.mac} device={d} busy={bt.busy} />
      ))}
    </ul>
  );
  const toggle = (
    <button
      role="switch"
      aria-checked={bt.powered}
      class={styles.switch}
      title="Bluetooth on/off"
      onClick={() => command("bluetooth_power", !bt.powered)}
    />
  );
  return (
    <Panel title="Bluetooth" action={toggle}>
      {bt.failure && <p class={styles.failure}>{bt.failure}</p>}
      {!bt.powered ? (
        <Empty>Bluetooth is off.</Empty>
      ) : (
        <>
          <h2>My devices</h2>
          {mine.length ? rows(mine) : <Empty>None paired yet.</Empty>}
          <h2>
            Nearby
            <button disabled={bt.discovering} onClick={() => command("bluetooth_scan")}>
              {bt.discovering ? "Scanning…" : "Scan"}
            </button>
          </h2>
          {found.length ? rows(found) : <Empty>{bt.discovering ? "Looking for devices…" : "Press Scan to find devices."}</Empty>}
        </>
      )}
    </Panel>
  );
}

function AudioDevices({ title, direction, devices }: any) {
  const current = devices.find((d: any) => d.default) ?? devices[0];
  if (!current) {
    return (
      <>
        <h2>{title}</h2>
        <Empty>No device.</Empty>
      </>
    );
  }
  const mic = direction === "input";
  return (
    <>
      <h2>
        {title}
        <button
          class={styles.mute}
          title="Mute"
          aria-pressed={current.muted}
          onClick={() => command("mute", { direction, name: current.name })}
        >
          {mic ? "\ue04c" : volumeIcon(current)}
        </button>
      </h2>
      <VolumeCurve
        key={current.name}
        value={current.volume}
        max={Math.min(160, Math.max(150, current.volume))}
        onChange={(percent: number) => command("volume", { direction, name: current.name, percent })}
      />
      <ul>
        {devices.map((d: any) => (
          <li
            key={d.name}
            class={d.default ? `${styles.choice} ${styles.active}` : styles.choice}
            onClick={() => command("default_device", { direction, name: d.name })}
          >
            <span class={styles.glyph}>{d.default ? "\ue190" : ""}</span>
            <span class={`${styles.grow} ${styles.name}`} title={d.label}>
              {d.label}
            </span>
          </li>
        ))}
      </ul>
    </>
  );
}

function Audio() {
  const audio = state.audio.value;
  if (audio === undefined) return <Panel title="Sound" />;
  if (!audio) {
    return (
      <Panel title="Sound">
        <Empty>No audio server.</Empty>
      </Panel>
    );
  }
  return (
    <Panel title="Sound">
      <AudioDevices title="Output" direction="output" devices={audio.outputs} />
      <AudioDevices title="Input" direction="input" devices={audio.inputs} />
    </Panel>
  );
}

const EFFECTS = ["static", "breathing", "cycle", "strobe"];
const COLORS = [0xffffff, 0xff0000, 0xff8000, 0xffff00, 0x00ff00, 0x00ffff, 0x0040ff, 0xa000ff];

function KeyboardBacklight({ keyboard: k }: any) {
  const levels = keyboardLevels(k.max);
  const distance = ([, level]: [string, number]) => Math.abs(level - k.level);
  const nearest = levels.reduce((a, b) => (distance(b) < distance(a) ? b : a));
  const set = (effect: string, color: number) => command("keyboard_effect", { effect, color });
  return (
    <>
      <h2>Keyboard</h2>
      <div class={styles.segments}>
        {levels.map(([name, level]) => (
          <button
            key={name}
            class={nearest[1] === level ? styles.primary : undefined}
            onClick={() => command("keyboard_level", level)}
          >
            {name}
          </button>
        ))}
      </div>
      {k.rgb === "ready" && (
        <>
          <div class={styles.segments}>
            {EFFECTS.map((name) => (
              <button
                key={name}
                class={k.effect === name ? styles.primary : undefined}
                onClick={() => set(name, k.color)}
              >
                {name[0].toUpperCase() + name.slice(1)}
              </button>
            ))}
          </div>
          <div class={styles.swatches}>
            {COLORS.map((color) => {
              const css = `#${color.toString(16).padStart(6, "0")}`;
              return (
                <button
                  key={color}
                  title={css}
                  aria-pressed={k.effect !== null && k.color === color}
                  style={`background: ${css}`}
                  onClick={() => set(k.effect ?? "static", color)}
                />
              );
            })}
          </div>
        </>
      )}
      {k.rgb === "locked" && (
        <p class={`${styles.empty} ${styles.notice}`}>
          Effects and colour need a one-time permission: run <b>sudo make kbd-rules</b> in minidesktop/bar.
        </p>
      )}
    </>
  );
}

function Brightness() {
  const backlight = state.backlight.value;
  const keyboard = state.keyboard.value;
  if (backlight === undefined) return <Panel title="Brightness" />;
  return (
    <Panel title="Brightness">
      {backlight ? (
        <div class={styles.level}>
          <span class={styles.glyph}>{"\ue1c3"}</span>
          <Slider value={backlight.percent} min={1} onChange={(v: number) => command("brightness", v)} />
          <output>{backlight.percent}%</output>
        </div>
      ) : (
        <Empty>No backlight.</Empty>
      )}
      {keyboard && <KeyboardBacklight keyboard={keyboard} />}
    </Panel>
  );
}

const duration = (minutes: number) => `${Math.floor(minutes / 60)} h ${String(minutes % 60).padStart(2, "0")} min`;
const fixed = (n: number | null, unit: string, digits = 1) => (n === null ? null : `${n.toFixed(digits)} ${unit}`);

function BatteryDetails({ battery: b }: any) {
  const charging = b.status === "Charging";
  const rows: Array<[string, any]> = [
    [charging ? "Full in" : "Time left", b.minutes === null ? null : duration(b.minutes)],
    [charging ? "Charging at" : "Power draw", b.watts ? fixed(b.watts, "W") : null],
    ["Power adapter", b.plugged_in ? "Plugged in" : "Unplugged"],
    ["Health", b.health === null ? null : `${Math.round(b.health)}% of design`],
    ["Full charge", fixed(b.full_wh, "Wh")],
    ["Design capacity", fixed(b.design_wh, "Wh")],
    ["Voltage", fixed(b.volts, "V", 2)],
    ["Charge limit", b.charge_limit === null ? null : `${b.charge_limit}%`],
    ["Cycles", b.cycles],
    ["Power profile", b.profile],
    ["Model", [b.manufacturer, b.model].filter(Boolean).join(" ") || null],
    ["Technology", b.technology],
  ];
  return (
    <>
      <div class={styles.charge}>
        <span class={`${styles.big} ${styles[batteryLevel(b.percent)] ?? ""}`}>
          {batteryIcon(b.percent, charging)} {b.percent}%
        </span>
        <span class={styles.sub}>{b.status}</span>
      </div>
      <div class={styles.meter}>
        <div style={`width: ${b.percent}%`} />
      </div>
      <dl>
        {rows
          .filter(([, v]) => v !== null)
          .map(([k, v]) => (
            <>
              <dt>{k}</dt>
              <dd>{v}</dd>
            </>
          ))}
      </dl>
    </>
  );
}

function Battery() {
  const batteries = state.power.value;
  const others = state.bluetooth.value?.devices.filter((d: any) => d.connected && d.battery !== null) ?? [];
  return (
    <Panel title="Battery">
      {batteries?.length === 0 && <Empty>No battery.</Empty>}
      {batteries?.map((b: any) => (
        <BatteryDetails key={b.name} battery={b} />
      ))}
      {others.length > 0 && (
        <>
          <h2>Bluetooth devices</h2>
          <ul>
            {others.map((d: any) => (
              <>
                <li key={d.mac}>
                  <span class={styles.glyph}>{deviceIcon(d.icon)}</span>
                  <span class={`${styles.grow} ${styles.name}`}>{d.name}</span>
                  {!d.parts && (
                    <span class={styles[batteryLevel(d.battery)]}>
                      {batteryIcon(d.battery)} {d.battery}%
                    </span>
                  )}
                </li>
                {d.parts && <Parts device={d} />}
              </>
            ))}
          </ul>
        </>
      )}
    </Panel>
  );
}

function MenuRow({ item, entry }: any) {
  const { id: menu, path, label, depth, enabled, separator, submenu, toggle, checked, icon } = entry;
  if (separator) return <hr />;
  const open = submenu && unfolded.value.has(submenuKey(entry));
  const choose = () => {
    if (!submenu) {
      sendAction("tray-menu-click", { id: item, menu, path });
      return show(null);
    }
    const next = new Set(unfolded.value);
    if (!next.delete(submenuKey(entry))) next.add(submenuKey(entry));
    unfolded.value = next;
  };
  const mark = !toggle || !checked ? "" : toggle === "radio" ? "\ue191" : "\ue1ef";
  return (
    <button
      role="menuitem"
      disabled={!enabled}
      aria-checked={toggle ? checked : undefined}
      style={`padding-left: ${8 + depth * 16}px`}
      onClick={choose}
    >
      <span class={styles.glyph}>
        {toggle === "checkmark" ? (
          <i class={checked ? styles.on : undefined} />
        ) : icon ? (
          <img src={icon} alt="" />
        ) : (
          mark
        )}
      </span>
      <span class={`${styles.grow} ${styles.name}`}>{label}</span>
      {submenu && <span class={styles.arrow}>{open ? "▾" : "▸"}</span>}
    </button>
  );
}

function TrayMenu({ item, menu }: any) {
  return (
    <div class={styles.menu} role="menu">
      {visibleEntries(menu).map((entry) => (
        <MenuRow key={entry.id} item={item} entry={entry} />
      ))}
    </div>
  );
}

const panels: Record<string, any> = { bluetooth: Bluetooth, audio: Audio, brightness: Brightness, battery: Battery };
for (const kind of ["cpu", "memory", "vram"]) panels[kind] = () => <Stats kind={kind} />;

function Body({ width, children }: any) {
  const ref = useRef<HTMLDivElement>(null);
  useLayoutEffect(() => {
    const el = ref.current!;
    const measure = () => (contentHeight.value = el.offsetHeight);
    measure();
    const observer = new ResizeObserver(measure);
    observer.observe(el);
    return () => observer.disconnect();
  }, []);
  return (
    <div ref={ref} class={styles.body} style={`width: ${width - 2}px`}>
      {children}
    </div>
  );
}

export function Popout() {
  const drawn = useRef<any>(null);
  const open = shown.value;
  if (!open) drawn.current = null;
  else if (!open.name.startsWith("tray:") || trayItem(open.name)?.menu) drawn.current = open;
  const view = drawn.current;
  const item = view && trayItem(view.name);
  const ready = view && (!view.name.startsWith("tray:") || item?.menu);
  const width = ready ? widthOf(view.name) : 0;
  useLayoutEffect(() => {
    if (ready && (placed.peek()?.x !== view.x || placed.peek()?.w !== width)) placed.value = { x: view.x, w: width };
  });
  if (!ready) return null;
  const Shown = panels[view.name];

  const motion = leaving.value ? styles.leaving : open!.slide ? styles.entering : "";
  const height = contentHeight.value;
  return (
    <div
      data-panel
      class={`${styles.panel} ${motion}`}
      {...panelEvents}
      style={`left: ${view.x}px; width: ${width}px; ${height ? `height: ${height + 2}px` : ""}`}
    >
      <Body key={view.name} width={width}>
        {item ? <TrayMenu item={item.id} menu={item.menu} /> : <Shown />}
      </Body>
    </div>
  );
}
