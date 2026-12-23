// The contents of the popout panels, rendered inside the bar's page (see popout.js).

import { html, useRef, useState } from "./ui/index.js";
import { batteryIcon, batteryLevel, deviceIcon, earbudParts, sendAction, state, volumeIcon, wifiIcon } from "./common.js";
import { closePanel, panelEvents, leaving, shown, sizes } from "./popout.js";
import { Stats } from "./stats.js";

/**
 * A range input that sends while being dragged (at most every 60 ms, plus the final value) and
 * ignores pushed values until the drag is over, so the thumb doesn't jump back.
 */
function Slider({ value, min = 0, max = 100, onChange }) {
  const [drag, setDrag] = useState(null);
  const pending = useRef({ timer: 0, value: 0 });
  const send = (v) => {
    pending.current.value = v;
    pending.current.timer ||= setTimeout(() => {
      pending.current.timer = 0;
      onChange(pending.current.value);
    }, 60);
  };
  const shown = drag ?? value;
  return html`<input type="range" min=${min} max=${max} value=${shown}
    style=${`--fill: ${((shown - min) / (max - min)) * 100}%`}
    onInput=${(e) => { const v = Number(e.target.value); setDrag(v); send(v); }}
    onChange=${() => setTimeout(() => setDrag(null), 400)}
    onWheel=${(e) => {
      e.preventDefault();
      onChange(Math.min(max, Math.max(min, shown + (e.deltaY < 0 ? 5 : -5))));
    }} />`;
}

function Panel({ title, action, children }) {
  return html`
    <header>
      <h1>${title}</h1>
      ${action}
      <button class="close" title="Close (Esc)" onClick=${closePanel}>✕</button>
    </header>
    <main>${children}</main>`;
}

const Empty = ({ children }) => html`<p class="empty">${children}</p>`;

/** Left, right and case side by side; a part the earbuds don't report is shown as absent. */
function Parts({ device }) {
  return html`<li class="parts">${earbudParts(device).map(([label, part]) => html`
    <span key=${label} class=${part ? "part" : "part absent"}>
      <span class="sub">${{ L: "Left", R: "Right" }[label] ?? label}</span>
      ${part
        ? html`<span class=${batteryLevel(part.battery)}>${batteryIcon(part.battery, part.charging)} ${part.battery}%</span>`
        : html`<span>not seen</span>`}
    </span>`)}</li>`;
}

function BluetoothRow({ device, busy }) {
  const { mac, name, icon, paired, connected, battery } = device;
  const working = busy === mac;
  const act = (verb) => sendAction(`bluetooth-${verb}`, { mac });
  const primary = connected ? "disconnect" : paired ? "connect" : "pair";
  return html`
    <li class=${connected && "active"}>
      <span class="glyph">${deviceIcon(icon)}</span>
      <span class="grow">
        <span class="name">${name}</span>
        <span class="sub">
          ${working ? "Working…" : connected ? "Connected" : paired ? "Paired" : "Not paired"}
          ${battery !== null && connected && !device.parts && html` · <span class=${batteryLevel(battery)}>${batteryIcon(battery)} ${battery}%</span>`}
        </span>
      </span>
      ${paired && !connected && html`<button class="quiet" title="Forget this device" disabled=${!!busy}
        onClick=${() => act("remove")}>${"\ue1e6"}</button>`}
      <button class=${!connected && "primary"} disabled=${!!busy} onClick=${() => act(primary)}>
        ${primary[0].toUpperCase() + primary.slice(1)}</button>
    </li>
    ${connected && device.parts && html`<${Parts} device=${device} />`}`;
}

function Bluetooth() {
  const bt = state.bluetooth.value;
  if (bt === undefined) return html`<${Panel} title="Bluetooth" />`;
  if (!bt) return html`<${Panel} title="Bluetooth"><${Empty}>No Bluetooth adapter.<//><//>`;
  const mine = bt.devices.filter((d) => d.paired || d.connected);
  const found = bt.devices.filter((d) => !d.paired && !d.connected);
  const rows = (list) => html`<ul>${list.map((d) => html`<${BluetoothRow} key=${d.mac} device=${d} busy=${bt.busy} />`)}</ul>`;
  const toggle = html`<button role="switch" aria-checked=${bt.powered} class="switch" title="Bluetooth on/off"
    onClick=${() => sendAction("bluetooth-power", { delta: bt.powered ? -1 : 1 })}></button>`;
  return html`
    <${Panel} title="Bluetooth" action=${toggle}>
      ${bt.failure && html`<p class="failure">${bt.failure}</p>`}
      ${!bt.powered ? html`<${Empty}>Bluetooth is off.<//>` : html`
        <h2>My devices</h2>
        ${mine.length ? rows(mine) : html`<${Empty}>None paired yet.<//>`}
        <h2>
          Nearby
          <button disabled=${bt.discovering} onClick=${() => sendAction("bluetooth-scan")}>
            ${bt.discovering ? "Scanning…" : "Scan"}</button>
        </h2>
        ${found.length ? rows(found) : html`<${Empty}>${bt.discovering ? "Looking for devices…" : "Press Scan to find devices."}<//>`}`}
    <//>`;
}

function WifiRow({ network, busy, open, onOpen }) {
  const { ssid, signal, security, active, uuid } = network;
  const [password, setPassword] = useState("");
  const working = busy !== null && (busy === ssid || busy === uuid);
  const connect = (more) => sendAction("network-connect", { ssid, ...more });
  const asks = !uuid && security === "password";
  const submit = (e) => {
    e.preventDefault();
    if (password.length < 8 && password.length !== 5) return;
    connect({ password });
    onOpen(null);
  };
  const status = working ? "Working…" : active ? "Connected" : uuid ? "Saved"
    : { open: "Open", password: "Secured", enterprise: "Enterprise login" }[security];
  return html`
    <li class=${active && "active"}>
      <span class="glyph">${wifiIcon(signal)}</span>
      <span class="grow">
        <span class="name" title=${ssid}>${ssid}</span>
        <span class="sub">${status} · ${signal}%</span>
      </span>
      ${uuid && html`<button class="quiet" title="Forget this network" disabled=${busy !== null}
        onClick=${() => sendAction("network-forget", { uuid })}>${"\ue1e6"}</button>`}
      ${active && uuid
        ? html`<button disabled=${busy !== null} onClick=${() => sendAction("network-down", { uuid })}>Disconnect</button>`
        : active ? null
        : security === "enterprise" && !uuid
          ? html`<button onClick=${() => sendAction("network-settings")}>Set up</button>`
          : html`<button disabled=${busy !== null}
              onClick=${() => (asks ? onOpen(open ? null : ssid) : connect())}>${open ? "Cancel" : "Connect"}</button>`}
    </li>
    ${open && asks && html`
      <li class="secret">
        <form onSubmit=${submit}>
          <input type="password" placeholder="Password" maxlength="64" autocomplete="off" value=${password}
            ref=${(input) => input && !input.dataset.focused && (input.dataset.focused = "1") && input.focus()}
            onInput=${(e) => setPassword(e.target.value)} />
          <button class="primary" disabled=${busy !== null || (password.length < 8 && password.length !== 5)}>Join</button>
        </form>
      </li>`}`;
}

function ConnectionRow({ connection: { uuid, name, active }, busy, glyph }) {
  return html`
    <li class=${active && "active"}>
      <span class="glyph">${glyph}</span>
      <span class="grow">
        <span class="name" title=${name}>${name}</span>
        <span class="sub">${busy === uuid ? "Working…" : active ? "Connected" : "Not connected"}</span>
      </span>
      <button disabled=${busy !== null} onClick=${() => sendAction(active ? "network-down" : "network-up", { uuid })}>
        ${active ? "Disconnect" : "Connect"}</button>
    </li>`;
}

const reach = { limited: "Connected, but there is no internet.", portal: "This network needs you to sign in from a browser." };

function Network() {
  const net = state.network.value;
  // The network whose password is being asked for.
  const [asking, setAsking] = useState(null);
  if (net === undefined) return html`<${Panel} title="Network" />`;
  if (!net) return html`<${Panel} title="Network"><${Empty}>NetworkManager is not running.<//><//>`;
  const toggle = net.wifi && html`<button role="switch" aria-checked=${net.enabled} class="switch" title="Wi-Fi on/off"
    onClick=${() => sendAction("network-wifi", { delta: net.enabled ? -1 : 1 })}></button>`;
  const rows = (list, glyph) => html`<ul>${list.map((c) =>
    html`<${ConnectionRow} key=${c.uuid} connection=${c} busy=${net.busy} glyph=${glyph} />`)}</ul>`;
  // A cable is only worth a row while it is in use.
  const wired = net.wired.filter((c) => c.active);
  return html`
    <${Panel} title="Network" action=${toggle}>
      ${net.failure && html`<p class="failure">${net.failure}</p>`}
      ${reach[net.connectivity] && html`<p class="warning notice">${reach[net.connectivity]}</p>`}
      ${wired.length > 0 && html`<h2>Wired</h2>${rows(wired, "\ue19c")}`}
      ${net.wifi && (!net.enabled ? html`<${Empty}>Wi-Fi is off.<//>` : html`
        <h2>
          Wi-Fi
          <button disabled=${net.scanning} onClick=${() => sendAction("network-scan")}>
            ${net.scanning ? "Scanning…" : "Scan"}</button>
        </h2>
        ${net.networks.length
          ? html`<ul>${net.networks.map((n) => html`
              <${WifiRow} key=${n.ssid} network=${n} busy=${net.busy} open=${asking === n.ssid} onOpen=${setAsking} />`)}</ul>`
          : html`<${Empty}>${net.scanning ? "Looking for networks…" : "No networks found."}<//>`}`)}
      ${net.vpns.length > 0 && html`<h2>VPN</h2>${rows(net.vpns, "\ue1a8")}`}
      <h2>More<button onClick=${() => sendAction("network-settings")}>Settings…</button></h2>
    <//>`;
}

function AudioDevices({ title, direction, devices }) {
  const current = devices.find((d) => d.default) ?? devices[0];
  if (!current) return html`<h2>${title}</h2><${Empty}>No device.<//>`;
  const send = (verb, more) => sendAction(`audio-${verb}`, { direction, name: current.name, ...more });
  const mic = direction === "input";
  return html`
    <h2>${title}</h2>
    <div class="level">
      <button class="glyph" title="Mute" aria-pressed=${current.muted} onClick=${() => send("mute")}>
        ${mic ? "\ue04c" : volumeIcon(current)}</button>
      <${Slider} value=${current.volume} max=${Math.min(150, Math.max(100, current.volume))}
        onChange=${(v) => send("volume", { delta: v })} />
      <output>${current.volume}%</output>
    </div>
    <ul>${devices.map((d) => html`
      <li key=${d.name} class=${["choice", d.default && "active"].filter(Boolean).join(" ")}
        onClick=${() => sendAction("audio-default", { direction, name: d.name })}>
        <span class="glyph">${d.default ? "\ue190" : ""}</span>
        <span class="grow name" title=${d.label}>${d.label}</span>
      </li>`)}</ul>`;
}

function Audio() {
  const audio = state.audio.value;
  if (audio === undefined) return html`<${Panel} title="Sound" />`;
  if (!audio) return html`<${Panel} title="Sound"><${Empty}>No audio server.<//><//>`;
  return html`
    <${Panel} title="Sound">
      <${AudioDevices} title="Output" direction="output" devices=${audio.outputs} />
      <${AudioDevices} title="Input" direction="input" devices=${audio.inputs} />
    <//>`;
}

function Brightness() {
  const backlight = state.backlight.value;
  if (backlight === undefined) return html`<${Panel} title="Brightness" />`;
  if (!backlight) return html`<${Panel} title="Brightness"><${Empty}>No backlight.<//><//>`;
  return html`
    <${Panel} title="Brightness">
      <div class="level">
        <span class="glyph">${"\ue1c3"}</span>
        <${Slider} value=${backlight.percent} min=${1}
          onChange=${(v) => sendAction("brightness-set", { delta: v })} />
        <output>${backlight.percent}%</output>
      </div>
    <//>`;
}

const duration = (minutes) => `${Math.floor(minutes / 60)} h ${String(minutes % 60).padStart(2, "0")} min`;
const fixed = (n, unit, digits = 1) => (n === null ? null : `${n.toFixed(digits)} ${unit}`);

function BatteryDetails({ battery: b }) {
  const charging = b.status === "Charging";
  const rows = [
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
  return html`
    <div class="charge">
      <span class="big ${batteryLevel(b.percent)}">${batteryIcon(b.percent, charging)} ${b.percent}%</span>
      <span class="sub">${b.status}</span>
    </div>
    <div class="meter"><div style=${`width: ${b.percent}%`}></div></div>
    <dl>${rows.filter(([, v]) => v !== null).map(([k, v]) => html`<dt>${k}</dt><dd>${v}</dd>`)}</dl>`;
}

function Battery() {
  const batteries = state.power.value;
  const others = state.bluetooth.value?.devices.filter((d) => d.connected && d.battery !== null) ?? [];
  return html`
    <${Panel} title="Battery">
      ${batteries?.length === 0 && html`<${Empty}>No battery.<//>`}
      ${batteries?.map((b) => html`<${BatteryDetails} key=${b.name} battery=${b} />`)}
      ${others.length > 0 && html`
        <h2>Bluetooth devices</h2>
        <ul>${others.map((d) => html`
          <li key=${d.mac}>
            <span class="glyph">${deviceIcon(d.icon)}</span>
            <span class="grow name">${d.name}</span>
            ${!d.parts && html`<span class=${batteryLevel(d.battery)}>${batteryIcon(d.battery)} ${d.battery}%</span>`}
          </li>
          ${d.parts && html`<${Parts} device=${d} />`}`)}</ul>`}
    <//>`;
}

const panels = { network: Network, bluetooth: Bluetooth, audio: Audio, brightness: Brightness, battery: Battery };
// These open while the pointer rests on their readout in the bar.
for (const kind of ["cpu", "memory", "vram"]) panels[kind] = () => html`<${Stats} kind=${kind} />`;

export function Popout() {
  const open = shown.value;
  if (!open) return null;
  const Shown = panels[open.name];
  const [width, height] = sizes[open.name];
  // The key makes switching panels start afresh.
  const motion = leaving.value ? "leaving" : open.slide ? "entering" : "";
  return html`<div key=${open.name} class=${`panel ${motion}`} style=${`left: ${open.x}px; width: ${width}px; height: ${height}px`} ...${panelEvents}>
    <${Shown} />
  </div>`;
}
