// md-bar's page. What it shows arrives on the channels of md-bar's aerogel capabilities.

import { cx } from "@aerogel/ui";
import { DesktopTheme } from "../DesktopTheme";
import { render } from "preact";
import { useEffect, useMemo, useRef, useState } from "preact/hooks";
import { call, lowestBattery, state, wholeBattery } from "../../bar/src/common";
import {
  AppsIcon,
  BatteryIcon,
  BluetoothGlyph,
  BrightnessIcon,
  CpuIcon,
  DeviceIcon,
  GpuIcon,
  MemoryIcon,
  OverviewIcon,
  PowerIcon,
  TailscaleIcon,
  VolumeIcon,
} from "./icons";
import { Popout } from "./panels/Popout";
import { PowerMenu } from "./PowerMenu";
import { DinoRun } from "./DinoRun";
import { RainbowCat } from "./RainbowCat";
import { gameKeyboard, readout, shown, watchPanels } from "../../bar/src/popout";
import { focusOrder, screens, type Tile } from "../../bar/src/screens";
import { View } from "../../bar/src/view";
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

function Clock({ onDate, onTime }: { onDate: () => void; onTime: () => void }) {
  const [now, setNow] = useState(() => new Date());
  const [shift, setShift] = useState(0);
  useEffect(() => {
    const timer = setTimeout(() => setNow(new Date()), 60005 - (Date.now() % 60000));
    return () => clearTimeout(timer);
  }, [now]);
  const date = now.toLocaleDateString("en-GB", { weekday: "short", day: "2-digit", month: "short" }).replace(",", "");
  const time = now.toLocaleTimeString("en-GB", { hour: "2-digit", minute: "2-digit" });
  return (
    <div
      class={styles.clock}
      title={calendar(now.getFullYear(), now.getMonth() + shift)}
      onWheel={onWheel((dir) => setShift((n) => n + dir))}
      onMouseLeave={() => setShift(0)}
    >
      <span class={styles.date} onClick={(e) => e.detail === 3 && onDate()}>{date}</span>
      <span class={styles.time} onClick={(e) => {
        if (e.detail === 2) gameKeyboard("prepare");
        if (e.detail === 3) {
          gameKeyboard("play");
          onTime();
        }
      }}>{time}</span>
    </div>
  );
}

/** Everything clickable on the bar. */
function Item({
  active,
  open,
  tone,
  className,
  iconColor,
  ...props
}: {
  active?: boolean;
  open?: boolean;
  tone?: "warn" | "crit" | "subtle" | "danger";
  className?: string;
  iconColor?: string;
  [key: string]: any;
}) {
  return (
    <button
      type="button"
      class={cx(
        styles.item,
        active && styles.active,
        tone && styles[tone],
        className,
      )}
      data-open={open ? "true" : undefined}
      style={iconColor ? { "--icon-color": iconColor } : undefined}
      {...props}
    />
  );
}

function Glyph({ children }: { children: any }) {
  return <span class={styles.glyph}>{children}</span>;
}

function Percent({ children, fixed }: { children: number; fixed?: boolean }) {
  return (
    <span class={fixed ? styles.value : undefined}>
      {children}
      <span class={styles.unit}>%</span>
    </span>
  );
}

function Icon({ item }: any) {
  if (item.icon) return <img src={item.icon} alt="" />;
  return <>{(item.title || item.app_id || "?")[0].toUpperCase()}</>;
}

function Workspaces() {
  const list = state.workspaces.value;
  if (!list?.length) return null;
  return (
    <>
      <span class={styles.sep} aria-hidden="true" />
      {list.map((ws: any) => (
        <Item
          key={ws.id}
          active={ws.active}
          className={styles.ws}
          onClick={() => call("niri.focus_workspace", ws.id)}
        >
          {ws.idx}
        </Item>
      ))}
    </>
  );
}

const view = new View(() => window.innerWidth);

async function focusWindow(screen: Tile[], id: number) {
  for (const next of focusOrder(screen, id)) {
    // Only the last of these is sure to be published.
    view.focus(state.windows.value, next);
    await call("niri.focus_window", next);
  }
}

/** Windows that fill a screen together are joined. Those in view are lit, the focused one most. */
function Taskbar() {
  const list = state.windows.value;
  const inView = useMemo(() => view.follow(list ?? []), [list]);
  if (!list?.length) return null;
  const active = new Set(state.workspaces.value?.filter((ws: any) => ws.active).map((ws: any) => ws.id));
  return (
    <>
      <span class={styles.sep} aria-hidden="true" />
      {screens<any>(list, window.innerWidth).map((screen) => (
        <div key={screen[0].id} class={cx(styles.screen, screen.length > 1 && styles.joined)}>
          {screen.map(({ id, ...w }) => (
            <Item
              key={id}
              active={w.focused}
              className={cx(styles.task, active.has(w.workspace_id) && inView.has(id) && styles.inView)}
              title={`${w.title}\nLeft: focus · Middle: close · Right: maximize`}
              onClick={() => focusWindow(screen, id)}
              onMouseDown={onMiddle(() => call("niri.close_window", id))}
              onContextMenu={() => call("niri.maximize_window", id)}
            >
              <Icon item={w} />
            </Item>
          ))}
        </div>
      ))}
    </>
  );
}

function Tray() {
  const items = state.tray.value?.filter((item: any) => item.status !== "Passive") ?? [];
  if (!items.length) return null;
  return (
    <>
      {items.map((item: any) => {
        const { id } = item;
        const name = `tray:${id}`;
        const panel = item.hasMenu ? readout(name) : null;
        return (
          <Item
            key={id}
            className={styles.iconOnly}
            open={shown.value?.name === name}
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
      })}
      <span class={styles.sep} aria-hidden="true" />
    </>
  );
}

function Usage({
  panel,
  icon,
  color,
  value,
}: {
  panel: string;
  icon: any;
  color: string;
  value: number | null;
}) {
  if (value === null) return null;
  const tone = value >= 90 ? "crit" : value >= 75 ? "warn" : undefined;
  return (
    <Item
      tone={tone}
      iconColor={color}
      open={shown.value?.name === panel}
      {...readout(panel)}
    >
      <Glyph>{icon}</Glyph>
      <Percent fixed>{value}</Percent>
    </Item>
  );
}

function System() {
  const usage = state.usage.value;
  if (!usage) return null;
  const hasAny = usage.cpu !== null || usage.mem !== null || usage.vram !== null;
  if (!hasAny) return null;
  return (
    <>
      <Usage panel="cpu" icon={<CpuIcon />} color="var(--bar-cpu)" value={usage.cpu} />
      <Usage panel="memory" icon={<MemoryIcon />} color="var(--bar-mem)" value={usage.mem} />
      <Usage panel="vram" icon={<GpuIcon />} color="var(--bar-vram)" value={usage.vram} />
      <span class={styles.sep} aria-hidden="true" />
    </>
  );
}

function BluetoothDevice({ device }: any) {
  const battery = lowestBattery(device);
  const color =
    battery === null
      ? undefined
      : battery <= 10
        ? "var(--bar-red)"
        : battery <= 25
          ? "var(--bar-amber)"
          : undefined;
  return (
    <span class={styles.btDevice} style={color ? { color } : undefined}>
      <span class={styles.glyph} style={{ color: color ?? "var(--bar-audio)" }}>
        <DeviceIcon icon={device.icon} />
      </span>
      {battery !== null && <Percent>{battery}</Percent>}
    </span>
  );
}

function Bluetooth() {
  const bt = state.bluetooth.value;
  if (!bt) return null;
  return (
    <Item
      iconColor={bt.powered ? "var(--bar-bt)" : "var(--bar-dim)"}
      open={shown.value?.name === "bluetooth"}
      {...readout("bluetooth")}
    >
      <Glyph>
        <BluetoothGlyph off={!bt.powered} />
      </Glyph>
      {bt.powered &&
        bt.devices.filter((d: any) => d.connected).map((d: any) => <BluetoothDevice key={d.mac} device={d} />)}
    </Item>
  );
}

function Tailscale() {
  const tailscale = state.tailscale.value;
  if (!tailscale) return null;
  return (
    <Item
      className={styles.iconOnly}
      iconColor={tailscale.connected ? "var(--bar-tailscale)" : "var(--bar-dim)"}
      open={shown.value?.name === "tailscale"}
      {...readout("tailscale")}
    >
      <Glyph>
        <TailscaleIcon off={!tailscale.connected} />
      </Glyph>
    </Item>
  );
}

function Audio() {
  const outputs = state.audio.value?.outputs;
  const output = outputs?.find((d: any) => d.default) ?? outputs?.[0];
  if (!output) return null;
  return (
    <Item
      iconColor={output.muted ? "var(--bar-red)" : "var(--bar-audio)"}
      open={shown.value?.name === "audio"}
      {...readout("audio")}
      onContextMenu={() => call("sysinfo.mute")}
      onWheel={onWheel((delta) => call("sysinfo.volume_step", delta))}
    >
      <Glyph>
        <VolumeIcon device={output} />
      </Glyph>
      {output.muted ? <span class={styles.mutedLabel}>muted</span> : <Percent fixed>{output.volume}</Percent>}
    </Item>
  );
}

function Backlight() {
  const backlight = state.backlight.value;
  if (!backlight) return null;
  return (
    <Item
      iconColor="var(--bar-sun)"
      open={shown.value?.name === "brightness"}
      {...readout("brightness")}
      onWheel={onWheel((delta) => call("sysinfo.brightness_step", delta))}
    >
      <Glyph>
        <BrightnessIcon />
      </Glyph>
      <Percent fixed>{backlight.percent}</Percent>
    </Item>
  );
}

function Battery() {
  const battery = wholeBattery(state.power.value);
  if (!battery) return null;
  const tone = battery.percent <= 10 ? "crit" : battery.percent <= 25 ? "warn" : undefined;
  return (
    <Item
      tone={tone}
      iconColor={battery.charging ? "var(--bar-charge)" : "var(--bar-bat)"}
      open={shown.value?.name === "battery"}
      {...readout("battery")}
    >
      <Glyph>
        <BatteryIcon {...battery} />
      </Glyph>
      <Percent fixed>{battery.percent}</Percent>
    </Item>
  );
}

function App() {
  const [playing, setPlaying] = useState(false);
  const [flying, setFlying] = useState(false);
  const [christmas, setChristmas] = useState(false);
  const dots = useRef<HTMLSpanElement>(null);
  useEffect(() => {
    watchPanels();
    window.addEventListener("contextmenu", (e) => e.preventDefault());
    window.addEventListener("dragstart", (e) => e.preventDefault());
    window.addEventListener("mousedown", (e) => e.button === 1 && e.preventDefault());
  }, []);

  const hasRightControls = Boolean(state.tailscale.value || state.bluetooth.value);
  const hasPowerCluster = Boolean(state.audio.value?.outputs?.length || state.backlight.value || wholeBattery(state.power.value));

  return (
    <>
      <div
        class={styles.bar}
        onMouseMove={(e) => dots.current?.style.setProperty("--pointer-x", `${e.clientX}px`)}
      >
        <span class={styles.highlight} aria-hidden="true" />
        <span ref={dots} class={styles.dots} aria-hidden="true" />
        <div class={styles.left}>
          <Item tone="subtle" title="Open app launcher" onClick={() => call("shortcuts.launcher")}>
            <AppsIcon />
            <span>Apps</span>
          </Item>
          <Item
            tone="subtle"
            className={styles.iconOnly}
            title="Overview: see and drag all windows"
            onClick={() => call("niri.overview")}
          >
            <OverviewIcon />
          </Item>
          <Workspaces />
          <Taskbar />
        </div>
        <Clock onDate={() => setFlying(true)} onTime={() => setPlaying(true)} />
        <div class={styles.right}>
          <Tray />
          <System />
          <Tailscale />
          <Bluetooth />
          {hasRightControls && hasPowerCluster && <span class={styles.sep} aria-hidden="true" />}
          <Audio />
          <Backlight />
          <Battery />
          <span class={styles.sep} aria-hidden="true" />
          <Item
            tone="danger"
            className={styles.iconOnly}
            iconColor="var(--bar-muted)"
            aria-label="Power menu"
            onClick={() => call("shortcuts.power_menu")}
          >
            <Glyph>
              <PowerIcon />
            </Glyph>
          </Item>
        </div>
        {playing && <DinoRun onClose={() => {
          gameKeyboard("off");
          setPlaying(false);
        }} />}
      </div>
      {flying && (
        <RainbowCat christmas={christmas} onFinish={() => {
          setFlying(false);
          setChristmas(!christmas);
        }} />
      )}
      <Popout />
    </>
  );
}

render(
  <DesktopTheme layout="widget" iconSize={16} hasBackground={false}>
    {location.pathname.startsWith("/md-power-") ? <PowerMenu /> : <App />}
  </DesktopTheme>,
  document.getElementById("app")!,
);
