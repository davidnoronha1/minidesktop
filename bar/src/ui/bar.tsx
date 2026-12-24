// md-bar's page: the same widgets as the user's waybar, in a plain style.
// State arrives from GET /_md/state and as key patches over the aerogel bridge.

import "./page.css";

import { render } from "preact";
import { useEffect, useState } from "preact/hooks";
import {
  batteryIcon,
  batteryLevel,
  command,
  connect,
  deviceIcon,
  lowestBattery,
  sendAction,
  state,
  volumeIcon,
  wholeBattery,
} from "./common";
import { Popout } from "./panel";
import { readout, watchPanels } from "./popout";
import styles from "./bar.module.css";

function onMiddle(fn: () => void) {
  return (e: MouseEvent) => {
    if (e.button !== 1) return;
    e.preventDefault();
    fn();
  };
}

function onWheel(fn: (dir: number) => void) {
  return (e: WheelEvent) => {
    e.preventDefault();
    fn(e.deltaY < 0 ? 1 : -1);
  };
}

function calendar(year: number, month: number) {
  const first = new Date(year, month, 1);
  const cells = Array(first.getDay()).fill("  ");
  const days = new Date(year, month + 1, 0).getDate();
  for (let d = 1; d <= days; d++) cells.push(String(d).padStart(2));
  const lines = [first.toLocaleDateString("en-GB", { month: "long", year: "numeric" }), "Su Mo Tu We Th Fr Sa"];
  for (let i = 0; i < cells.length; i += 7) lines.push(cells.slice(i, i + 7).join(" "));
  return lines.join("\n");
}

function Clock() {
  const [now, setNow] = useState(() => new Date());
  const [shift, setShift] = useState(0);
  useEffect(() => {
    const timer = setTimeout(() => setNow(new Date()), 60005 - (Date.now() % 60000));
    return () => clearTimeout(timer);
  }, [now]);
  const date = now.toLocaleDateString("en-GB", { weekday: "short", day: "2-digit", month: "short" }).replace(",", "");
  return (
    <span
      title={calendar(now.getFullYear(), now.getMonth() + shift)}
      onWheel={onWheel((dir) => setShift((n) => n + dir))}
      onMouseLeave={() => setShift(0)}
    >
      {date}  {now.toLocaleTimeString("en-GB", { hour: "2-digit", minute: "2-digit" })}
    </span>
  );
}

function Icon({ item }: any) {
  if (item.icon) return <img src={item.icon} alt="" />;
  return <>{(item.title || item.app_id || "?")[0].toUpperCase()}</>;
}

function Workspaces() {
  return (
    state.workspaces.value?.map((ws: any) => (
      <button key={ws.id} class={ws.active ? styles.active : undefined} onClick={() => sendAction("workspace", { id: ws.id })}>
        {ws.idx}
      </button>
    )) ?? null
  );
}

function Taskbar() {
  return (
    state.windows.value?.map(({ id, ...w }: any) => (
      <button
        key={id}
        class={w.focused ? styles.active : undefined}
        title={`${w.title}\nLeft: focus · Middle: close · Right: maximize`}
        onClick={() => sendAction("window-activate", { id })}
        onMouseDown={onMiddle(() => sendAction("window-close", { id }))}
        onContextMenu={() => sendAction("window-maximize", { id })}
      >
        <Icon item={w} />
      </button>
    )) ?? null
  );
}

function Tray() {
  const items = state.tray.value?.filter((item: any) => item.status !== "Passive") ?? [];
  return items.map((item: any) => {
    const send = (action: string, more?: Record<string, unknown>) => sendAction(action, { id: item.id, ...more });
    const panel = item.hasMenu ? readout(`tray:${item.id}`) : null;
    return (
      <button
        key={item.id}
        title={panel ? undefined : item.tooltip || item.title}
        {...(panel || {})}
        onClick={(e) => {
          panel?.onClick(e);
          send("tray-activate");
        }}
        onMouseDown={onMiddle(() => send("tray-secondary"))}
        onContextMenu={(e) => panel?.onClick(e)}
        onWheel={onWheel((delta) => send("tray-scroll", { delta }))}
      >
        <Icon item={item} />
      </button>
    );
  });
}

function Stat({ panel, icon, value }: { panel: string; icon: string; value: number | null }) {
  if (value === null) return null;
  const level = value >= 90 ? styles.critical : value >= 75 ? styles.warning : "";
  return (
    <button class={`${styles.stat} ${level}`} {...readout(panel)}>
      {icon} <b>{value}%</b>
    </button>
  );
}

function System() {
  const usage = state.usage.value;
  if (!usage) return null;
  return (
    <>
      <Stat panel="cpu" icon={"\ue026"} value={usage.cpu} />
      <Stat panel="memory" icon={"\ue021"} value={usage.mem} />
      <Stat panel="vram" icon={"\ue09f"} value={usage.vram} />
    </>
  );
}

function Bluetooth() {
  const bt = state.bluetooth.value;
  if (!bt) return null;
  const connected = bt.devices.filter((d: any) => d.connected);
  return (
    <button {...readout("bluetooth")}>
      {!bt.powered ? "\ue00b off" : "\ue00b"}
      {bt.powered &&
        connected.map((d: any) => {
          const low = lowestBattery(d);
          return (
            <span key={d.mac} class={low === null ? styles.device : `${styles.device} ${styles[batteryLevel(low)] ?? ""}`}>
              {deviceIcon(d.icon)}
              {low === null ? "" : ` ${low}%`}
            </span>
          );
        })}
    </button>
  );
}

function Audio() {
  const output = state.audio.value?.outputs.find((d: any) => d.default) ?? state.audio.value?.outputs[0];
  if (!output) return null;
  return (
    <button
      {...readout("audio")}
      onContextMenu={() => command("mute")}
      onWheel={onWheel((delta) => command("volume_step", delta))}
    >
      {volumeIcon(output)} {output.muted ? "muted" : `${output.volume}%`}
    </button>
  );
}

function Backlight() {
  const backlight = state.backlight.value;
  if (!backlight) return null;
  return (
    <button {...readout("brightness")} onWheel={onWheel((delta) => command("brightness_step", delta))}>
      {"\ue1c3"} {backlight.percent}%
    </button>
  );
}

function Battery() {
  const battery = wholeBattery(state.power.value);
  if (!battery) return null;
  const { percent, charging } = battery;
  return (
    <button class={styles[batteryLevel(percent)]} {...readout("battery")}>
      {batteryIcon(percent, charging)} {percent}%
    </button>
  );
}

function App() {
  useEffect(() => {
    connect();
    watchPanels();
    window.addEventListener("mousedown", (e) => e.button === 1 && e.preventDefault());
  }, []);

  return (
    <>
      <nav class={styles.group}>
        <button title="Open app launcher" onClick={() => sendAction("launcher")}>
          Apps
        </button>
        <button title="Overview: see and drag all windows" onClick={() => sendAction("overview")}>
          {"\ue005"}
        </button>
        <Workspaces />
        <Taskbar />
      </nav>
      <Clock />
      <nav class={styles.group}>
        <Tray />
        <System />
        <Bluetooth />
        <Audio />
        <Backlight />
        <Battery />
        <button title="Lock / Log out / Suspend / Reboot / Shut down" onClick={() => sendAction("power")}>
          {"\ue00d"}
        </button>
      </nav>
      <Popout />
    </>
  );
}

render(<App />, document.getElementById("app")!);
