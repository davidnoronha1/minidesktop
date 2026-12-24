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
