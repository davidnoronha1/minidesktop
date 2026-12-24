// Icons that depend on what they describe.

import {
  BatteryCharging,
  BatteryFull,
  BatteryLow,
  BatteryMedium,
  Bluetooth,
  Gamepad2,
  Headphones,
  Laptop,
  Monitor,
  Smartphone,
  Volume,
  Volume1,
  Volume2,
  VolumeX,
} from "lucide-preact";

export function BatteryIcon({ percent, charging }: { percent: number; charging?: boolean }) {
  if (charging) return <BatteryCharging />;
  return percent <= 25 ? <BatteryLow /> : percent <= 75 ? <BatteryMedium /> : <BatteryFull />;
}

export function VolumeIcon({ device }: any) {
  if (device.muted) return <VolumeX />;
  if (device.headphone) return <Headphones />;
  return device.volume < 33 ? <Volume /> : device.volume < 66 ? <Volume1 /> : <Volume2 />;
}

/** `icon` is the device's icon name from BlueZ. */
export function DeviceIcon({ icon }: { icon: string }) {
  if (icon.startsWith("audio")) return <Headphones />;
  if (icon === "input-gaming") return <Gamepad2 />;
  if (icon === "computer") return <Laptop />;
  return <Bluetooth />;
}

/** Tailscale's logo: a grid of dots with a T in it, or only the grid when `off`. */
export function TailscaleIcon({ off }: { off?: boolean }) {
  const lit = [3, 4, 5, 7];
  return (
    <svg width="15" height="15" viewBox="0 0 15 15" fill="currentColor" aria-hidden="true">
      {Array.from({ length: 9 }, (_, i) => (
        <circle
          key={i}
          cx={2.5 + (i % 3) * 5}
          cy={2.5 + Math.floor(i / 3) * 5}
          r="1.9"
          opacity={!off && lit.includes(i) ? 1 : 0.35}
        />
      ))}
    </svg>
  );
}

/** `os` is Tailscale's name for a computer's system. */
export function ComputerIcon({ os }: { os: string }) {
  return /^(android|ios)$/i.test(os) ? <Smartphone /> : /^(macos|windows|linux)$/i.test(os) ? <Laptop /> : <Monitor />;
}
