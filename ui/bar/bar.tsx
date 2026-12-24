// md-bar's page. What it shows arrives on the channels of md-bar's aerogel capabilities.

import { DesktopTheme } from "../DesktopTheme";
import { Button, Flex, Grid, Text } from "@radix-ui/themes";
import {
  Bluetooth as BluetoothIcon,
  BluetoothOff,
  Cpu,
  Gpu,
  Layers,
  MemoryStick,
  Power,
  Sun,
} from "lucide-preact";
import { render } from "preact";
import { useEffect, useState } from "preact/hooks";
import { call, lowestBattery, state, wholeBattery } from "../../bar/src/common";
import { batteryColor } from "./batteryColor";
import { BatteryIcon, DeviceIcon, TailscaleIcon, VolumeIcon } from "./icons";
import { Popout } from "./panels/Popout";
import { readout, watchPanels } from "../../bar/src/popout";
import styles from "./bar.module.css";
import "../widget.css";
import "./page.css";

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
    <Text
      size="2"
      title={calendar(now.getFullYear(), now.getMonth() + shift)}
      onWheel={onWheel((dir) => setShift((n) => n + dir))}
      onMouseLeave={() => setShift(0)}
    >
      {date}&ensp;{now.toLocaleTimeString("en-GB", { hour: "2-digit", minute: "2-digit" })}
    </Text>
  );
}

/** Everything clickable on the bar. */
const Item = ({ active, ...props }: any) =>
  active ? (
    <Button size="1" {...props} />
  ) : (
    <Button size="1" variant="ghost" color="gray" highContrast style={{ margin: 0 }} {...props} />
  );

const Percent = ({ children }: any) => <span class={styles.percent}>{children}%</span>;

function Icon({ item }: any) {
  if (item.icon) return <img src={item.icon} alt="" />;
  return <>{(item.title || item.app_id || "?")[0].toUpperCase()}</>;
}

function Workspaces() {
  return (
    state.workspaces.value?.map((ws: any) => (
      <Item key={ws.id} active={ws.active} onClick={() => call("niri.focus_workspace", ws.id)}>
        {ws.idx}
      </Item>
    )) ?? null
  );
}

function Taskbar() {
  return (
    state.windows.value?.map(({ id, ...w }: any) => (
      <Item
        key={id}
        active={w.focused}
        title={`${w.title}\nLeft: focus · Middle: close · Right: maximize`}
        onClick={() => call("niri.focus_window", id)}
        onMouseDown={onMiddle(() => call("niri.close_window", id))}
        onContextMenu={() => call("niri.maximize_window", id)}
      >
        <Icon item={w} />
      </Item>
    )) ?? null
  );
}

function Tray() {
  const items = state.tray.value?.filter((item: any) => item.status !== "Passive") ?? [];
  return items.map((item: any) => {
    const { id } = item;
    const panel = item.hasMenu ? readout(`tray:${id}`) : null;
    return (
      <Item
        key={id}
        title={panel ? undefined : item.tooltip || item.title}
        {...panel}
        onClick={(e: MouseEvent) => {
          panel?.onClick(e);
          call("tray.activate", { id });
        }}
        onMouseDown={onMiddle(() => call("tray.secondary", { id }))}
        onContextMenu={(e: MouseEvent) => panel?.onClick(e)}
        onWheel={onWheel((delta) => call("tray.scroll", { id, delta }))}
      >
        <Icon item={item} />
      </Item>
    );
  });
}

function Usage({ panel, icon, value }: { panel: string; icon: any; value: number | null }) {
  if (value === null) return null;
  return (
    <Item color={value >= 90 ? "red" : value >= 75 ? "amber" : "gray"} highContrast={value < 75} {...readout(panel)}>
      {icon}
      <Percent>{value}</Percent>
    </Item>
  );
}

function System() {
  const usage = state.usage.value;
  if (!usage) return null;
  return (
    <>
      <Usage panel="cpu" icon={<Cpu />} value={usage.cpu} />
      <Usage panel="memory" icon={<MemoryStick />} value={usage.mem} />
      <Usage panel="vram" icon={<Gpu />} value={usage.vram} />
    </>
  );
}

function BluetoothDevice({ device }: any) {
  const battery = lowestBattery(device);
  return (
    <Text color={battery === null ? undefined : batteryColor(battery)} style={{ display: "contents" }}>
      <DeviceIcon icon={device.icon} />
      {battery !== null && `${battery}%`}
    </Text>
  );
}

function Bluetooth() {
  const bt = state.bluetooth.value;
  if (!bt) return null;
  return (
    <Item {...readout("bluetooth")}>
      {bt.powered ? <BluetoothIcon /> : <BluetoothOff />}
      {bt.powered &&
        bt.devices.filter((d: any) => d.connected).map((d: any) => <BluetoothDevice key={d.mac} device={d} />)}
    </Item>
  );
}

function Tailscale() {
  const tailscale = state.tailscale.value;
  if (!tailscale) return null;
  return (
    <Item {...readout("tailscale")}>
      <TailscaleIcon off={!tailscale.connected} />
    </Item>
  );
}

function Audio() {
  const outputs = state.audio.value?.outputs;
  const output = outputs?.find((d: any) => d.default) ?? outputs?.[0];
  if (!output) return null;
  return (
    <Item
      {...readout("audio")}
      onContextMenu={() => call("sysinfo.mute")}
      onWheel={onWheel((delta) => call("sysinfo.volume_step", delta))}
    >
      <VolumeIcon device={output} />
      {output.muted ? "muted" : <Percent>{output.volume}</Percent>}
    </Item>
  );
}

function Backlight() {
  const backlight = state.backlight.value;
  if (!backlight) return null;
  return (
    <Item {...readout("brightness")} onWheel={onWheel((delta) => call("sysinfo.brightness_step", delta))}>
      <Sun />
      <Percent>{backlight.percent}</Percent>
    </Item>
  );
}

function Battery() {
  const battery = wholeBattery(state.power.value);
  if (!battery) return null;
  const color = batteryColor(battery.percent);
  return (
    <Item color={color ?? "gray"} highContrast={!color} {...readout("battery")}>
      <BatteryIcon {...battery} />
      <Percent>{battery.percent}</Percent>
    </Item>
  );
}

function App() {
  useEffect(() => {
    watchPanels();
    window.addEventListener("contextmenu", (e) => e.preventDefault());
    window.addEventListener("dragstart", (e) => e.preventDefault());
    window.addEventListener("mousedown", (e) => e.button === 1 && e.preventDefault());
  }, []);

  return (
    <>
      <Grid className={styles.bar} columns="1fr auto 1fr" align="center" px="1">
        <Flex align="center" gap="1">
          <Item title="Open app launcher" onClick={() => call("niri.launcher")}>
            Apps
          </Item>
          <Item title="Overview: see and drag all windows" onClick={() => call("niri.overview")}>
            <Layers />
          </Item>
          <Workspaces />
          <Taskbar />
        </Flex>
        <Clock />
        <Flex align="center" justify="end">
          <Tray />
          <System />
          <Tailscale />
          <Bluetooth />
          <Audio />
          <Backlight />
          <Battery />
          <Item title="Lock / Log out / Suspend / Reboot / Shut down" onClick={() => call("niri.power_menu")}>
            <Power />
          </Item>
        </Flex>
      </Grid>
      <Popout />
    </>
  );
}

render(
  <DesktopTheme layout="widget" iconSize={15} hasBackground={false}>
    <App />
  </DesktopTheme>,
  document.getElementById("app")!,
);
