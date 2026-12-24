// The screen the layouts are drawn for, and its background colour. Both are remembered.

import { computed, effect, signal } from "@aerogel/ui/signals";
import { screenResolution } from "/screen.js";
import { defaultPreviewColor } from "../../ui/image-viewer/appearance";

export const PRESETS = [
  { size: "1920x1080", label: "1080p" },
  { size: "2560x1440", label: "1440p" },
  { size: "3840x2160", label: "4K" },
  { size: "2560x1080", label: "ultrawide" },
  { size: "3440x1440", label: "ultrawide 1440p" },
  { size: "1366x768", label: "laptop" },
  { size: "1280x800", label: "laptop" },
  { size: "1080x1920", label: "portrait" },
];

function remembered(key: string, fallback: string) {
  const value = signal(localStorage.getItem(key) ?? fallback);
  effect(() => localStorage.setItem(key, value.value));
  return value;
}

/** "screen", "custom" or a preset's size. */
export const resolution = remembered("mdw.res", "screen");
export const customSize = remembered("mdw.custom", "1920x1080");
export const color = remembered("mdw.color", defaultPreviewColor);

export function parseSize(size: string) {
  const [w, h] = size.split("x").map(Number);
  return { w, h };
}

export const output = computed((): { w: number; h: number } => {
  if (resolution.value === "screen") return screenResolution();
  return parseSize(resolution.value === "custom" ? customSize.value : resolution.value);
});
