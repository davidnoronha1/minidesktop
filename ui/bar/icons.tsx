// Crisp 16×16 filled/duotone icons drawn on an integer pixel grid.

import type { JSX } from "preact";

function Svg({ children, class: className }: { children: any; class?: string }): JSX.Element {
  return (
    <svg
      class={className}
      width="16"
      height="16"
      viewBox="0 0 16 16"
      fill="currentColor"
      aria-hidden="true"
    >
      {children}
    </svg>
  );
}

/** 2×2 rounded grid for the app launcher button. */
export function AppsIcon() {
  return (
    <Svg>
      <rect x="2" y="2" width="5" height="5" rx="1.5" />
      <rect x="9" y="2" width="5" height="5" rx="1.5" opacity="0.65" />
      <rect x="2" y="9" width="5" height="5" rx="1.5" opacity="0.65" />
      <rect x="9" y="9" width="5" height="5" rx="1.5" />
    </Svg>
  );
}

/** Tiled window layout for niri's overview. */
export function OverviewIcon() {
  return (
    <Svg>
      <rect x="1" y="2" width="6" height="12" rx="1.5" />
      <rect x="9" y="2" width="6" height="5" rx="1.5" opacity="0.5" />
      <rect x="9" y="9" width="6" height="5" rx="1.5" opacity="0.8" />
    </Svg>
  );
}

/** Bold chip silhouette with chunky pins (no blurry hairline grid). */
export function CpuIcon() {
  return (
    <Svg>
      <rect x="5" y="1" width="2" height="2" rx="0.5" opacity="0.55" />
      <rect x="9" y="1" width="2" height="2" rx="0.5" opacity="0.55" />
      <rect x="5" y="13" width="2" height="2" rx="0.5" opacity="0.55" />
      <rect x="9" y="13" width="2" height="2" rx="0.5" opacity="0.55" />
      <rect x="1" y="5" width="2" height="2" rx="0.5" opacity="0.55" />
      <rect x="1" y="9" width="2" height="2" rx="0.5" opacity="0.55" />
      <rect x="13" y="5" width="2" height="2" rx="0.5" opacity="0.55" />
      <rect x="13" y="9" width="2" height="2" rx="0.5" opacity="0.55" />
      <path
        fill-rule="evenodd"
        d="M5 4h6a1 1 0 0 1 1 1v6a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1V5a1 1 0 0 1 1-1Zm1.5 2.5h3v3h-3v-3Z"
      />
    </Svg>
  );
}

/** Horizontal DIMM module with chip cutouts and keyed gold fingers. */
export function MemoryIcon() {
  return (
    <Svg>
      <path
        fill-rule="evenodd"
        d="M2.5 4h11A1.5 1.5 0 0 1 15 5.5v4A1.5 1.5 0 0 1 13.5 11h-11A1.5 1.5 0 0 1 1 9.5v-4A1.5 1.5 0 0 1 2.5 4ZM3 6h2v3H3V6Zm4 0h2v3H7V6Zm4 0h2v3h-2V6Z"
      />
      <rect x="2" y="12" width="2" height="2" rx="0.5" opacity="0.55" />
      <rect x="5" y="12" width="2" height="2" rx="0.5" opacity="0.55" />
      <rect x="9" y="12" width="2" height="2" rx="0.5" opacity="0.55" />
      <rect x="12" y="12" width="2" height="2" rx="0.5" opacity="0.55" />
    </Svg>
  );
}

/** Solid graphics card with fan cutout, mounting bracket, and PCIe tab. */
export function GpuIcon() {
  return (
    <Svg>
      <rect x="1" y="2" width="2" height="12" rx="0.75" opacity="0.55" />
      <path
        fill-rule="evenodd"
        d="M3 4h10.5A1.5 1.5 0 0 1 15 5.5v4A1.5 1.5 0 0 1 13.5 11H3V4Zm8 1.5a2 2 0 1 0 0 4 2 2 0 0 0 0-4Zm-6 1h2v2H5v-2Z"
      />
      <circle cx="11" cy="7.5" r="0.9" />
      <rect x="5" y="12" width="6" height="2" rx="0.5" opacity="0.55" />
    </Svg>
  );
}

/** Solid power plug shown next to the battery when plugged in / charging. */
export function PlugIcon() {
  return (
    <Svg>
      <rect x="5" y="2" width="2" height="4" rx="0.75" opacity="0.75" />
      <rect x="9" y="2" width="2" height="4" rx="0.75" opacity="0.75" />
      <path d="M3 6h10v2.5A4.5 4.5 0 0 1 8.5 13h-1A4.5 4.5 0 0 1 3 8.5V6Z" />
      <rect x="7" y="12" width="2" height="3" rx="0.75" opacity="0.75" />
    </Svg>
  );
}

/** Duotone horizontal battery whose inner fill tracks `percent` smoothly. */
export function BatteryIcon({ percent, charging }: { percent: number; charging?: boolean }) {
  const clamped = Math.max(0, Math.min(100, percent));
  const fillW = clamped === 0 ? 0 : Math.max(2, Math.round((clamped / 100) * 10));
  return (
    <>
      {charging && <PlugIcon />}
      <Svg>
        <rect x="1" y="4" width="12" height="8" rx="2" opacity="0.34" />
        <rect x="14" y="6" width="1.5" height="4" rx="0.75" opacity="0.55" />
        {fillW > 0 && <rect x="2" y="5" width={fillW} height="6" rx="1" />}
      </Svg>
    </>
  );
}

/** Solid speaker with duotone wave arcs (or crisp X when muted). */
export function VolumeIcon({ device }: any) {
  const speaker = <path d="M2 6h2.5L8 3v10L4.5 10H2a1 1 0 0 1-1-1V7a1 1 0 0 1 1-1Z" />;
  if (device.muted) {
    return (
      <Svg>
        {speaker}
        <path
          d="M10.5 6l4 4m0-4l-4 4"
          fill="none"
          stroke="currentColor"
          stroke-width="1.75"
          stroke-linecap="round"
        />
      </Svg>
    );
  }
  if (device.headphone) return <HeadphonesIcon />;
  const v = device.volume ?? 0;
  return (
    <Svg>
      {speaker}
      <path
        d="M10.5 5.6a3.4 3.4 0 0 1 0 4.8"
        fill="none"
        stroke="currentColor"
        stroke-width="1.75"
        stroke-linecap="round"
        opacity={v >= 33 ? 1 : 0.25}
      />
      <path
        d="M12.9 3.5a6.3 6.3 0 0 1 0 9"
        fill="none"
        stroke="currentColor"
        stroke-width="1.75"
        stroke-linecap="round"
        opacity={v >= 66 ? 1 : 0.25}
      />
    </Svg>
  );
}

/** Bold center disk with soft pill rays (avoids jagged diagonal strokes). */
export function BrightnessIcon() {
  return (
    <Svg>
      <circle cx="8" cy="8" r="3" />
      <rect x="7" y="1" width="2" height="2.2" rx="1" />
      <rect x="7" y="12.8" width="2" height="2.2" rx="1" />
      <rect x="1" y="7" width="2.2" height="2" rx="1" />
      <rect x="12.8" y="7" width="2.2" height="2" rx="1" />
      <circle cx="3.6" cy="3.6" r="1.05" opacity="0.7" />
      <circle cx="12.4" cy="3.6" r="1.05" opacity="0.7" />
      <circle cx="3.6" cy="12.4" r="1.05" opacity="0.7" />
      <circle cx="12.4" cy="12.4" r="1.05" opacity="0.7" />
    </Svg>
  );
}

/** Crisp Bluetooth rune. */
export function BluetoothGlyph({ off }: { off?: boolean }) {
  return (
    <Svg>
      <path
        d="M4.5 5l7 6L8 14V2l3.5 3-7 6"
        fill="none"
        stroke="currentColor"
        stroke-width="1.7"
        stroke-linecap="round"
        stroke-linejoin="round"
        opacity={off ? 0.45 : 1}
      />
      {off && (
        <path
          d="M2.5 2.5l11 11"
          fill="none"
          stroke="currentColor"
          stroke-width="1.75"
          stroke-linecap="round"
        />
      )}
    </Svg>
  );
}

/** Filled headphones glyph. */
export function HeadphonesIcon() {
  return (
    <Svg>
      <path
        d="M3.5 9V8a4.5 4.5 0 0 1 9 0v1"
        fill="none"
        stroke="currentColor"
        stroke-width="2"
        stroke-linecap="round"
      />
      <rect x="2" y="8" width="3" height="6" rx="1.5" />
      <rect x="11" y="8" width="3" height="6" rx="1.5" />
    </Svg>
  );
}

/** Bold power button icon. */
export function PowerIcon() {
  return (
    <Svg>
      <path
        d="M5 4.2a5 5 0 1 0 6 0"
        fill="none"
        stroke="currentColor"
        stroke-width="1.9"
        stroke-linecap="round"
      />
      <rect x="7" y="1.5" width="2" height="6" rx="1" />
    </Svg>
  );
}

function GamepadIcon() {
  return (
    <Svg>
      <path
        fill-rule="evenodd"
        d="M4.5 4h7A3.5 3.5 0 0 1 15 7.5v2.2a2.3 2.3 0 0 1-3.9 1.6L10 10H6l-1.1 1.3A2.3 2.3 0 0 1 1 9.7V7.5A3.5 3.5 0 0 1 4.5 4ZM4.5 6.5h1v1h1v1h-1v1h-1v-1h-1v-1h1v-1Zm6.25.75a.85.85 0 1 1 0 1.7.85.85 0 0 1 0-1.7Zm1.6 1.5a.85.85 0 1 1 0 1.7.85.85 0 0 1 0-1.7Z"
      />
    </Svg>
  );
}

function LaptopIcon() {
  return (
    <Svg>
      <rect x="2" y="3" width="12" height="8" rx="1.5" />
      <rect x="1" y="12" width="14" height="2" rx="1" opacity="0.65" />
    </Svg>
  );
}

function MonitorIcon() {
  return (
    <Svg>
      <rect x="1.5" y="2" width="13" height="9" rx="1.5" />
      <rect x="7" y="11" width="2" height="2" opacity="0.7" />
      <rect x="4.5" y="12.5" width="7" height="1.5" rx="0.75" opacity="0.7" />
    </Svg>
  );
}

function SmartphoneIcon() {
  return (
    <Svg>
      <path
        fill-rule="evenodd"
        d="M5.5 1h5A1.5 1.5 0 0 1 12 2.5v11a1.5 1.5 0 0 1-1.5 1.5h-5A1.5 1.5 0 0 1 4 13.5v-11A1.5 1.5 0 0 1 5.5 1ZM7 12h2v1.2H7V12Z"
      />
    </Svg>
  );
}

/** `icon` is the device's icon name from BlueZ. */
export function DeviceIcon({ icon }: { icon: string }) {
  if (icon.startsWith("audio")) return <HeadphonesIcon />;
  if (icon === "input-gaming") return <GamepadIcon />;
  if (icon === "computer") return <LaptopIcon />;
  return <BluetoothGlyph />;
}

/** Tailscale's logo: an exact integer-aligned 3×3 dot grid with a T in it, dimmed when `off`. */
export function TailscaleIcon({ off }: { off?: boolean }) {
  const lit = [3, 4, 5, 7];
  return (
    <Svg>
      {Array.from({ length: 9 }, (_, i) => (
        <rect
          key={i}
          x={1 + (i % 3) * 5}
          y={1 + Math.floor(i / 3) * 5}
          width="4"
          height="4"
          rx="2"
          opacity={!off && lit.includes(i) ? 1 : 0.28}
        />
      ))}
    </Svg>
  );
}

/** `os` is Tailscale's name for a computer's system. */
export function ComputerIcon({ os }: { os: string }) {
  return /^(android|ios)$/i.test(os) ? (
    <SmartphoneIcon />
  ) : /^(macos|windows|linux)$/i.test(os) ? (
    <LaptopIcon />
  ) : (
    <MonitorIcon />
  );
}
