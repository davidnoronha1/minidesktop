import { Flex, Select, Text, TextField } from "@radix-ui/themes";
import { screenResolution } from "/screen.js";
import { color, customSize, parseSize, PRESETS, resolution } from "../../../image-viewer/src/output";
import styles from "./OutputControls.module.css";

const times = (size: string) => size.replace("x", "×");

function Resolution() {
  const { w, h, assumed } = screenResolution();
  return (
    <Flex align="center" gap="2">
      <Text size="2">Resolution</Text>
      <Select.Root
        value={resolution.value}
        onValueChange={(size) => {
          resolution.value = size;
        }}
      >
        <Select.Trigger id="res-select" aria-label="Resolution" />
        <Select.Content>
          <Select.Item value="screen">
            This screen · {w}×{h}
            {assumed && " (assumed)"}
          </Select.Item>
          {PRESETS.map(({ size, label }) => (
            <Select.Item key={size} value={size}>
              {times(size)} · {label}
            </Select.Item>
          ))}
          <Select.Item value="custom">Custom…</Select.Item>
        </Select.Content>
      </Select.Root>
    </Flex>
  );
}

const clamp = (value: string, old: number) => Math.min(16384, Math.max(64, Math.round(Number(value)) || old));

function CustomSize() {
  const { w, h } = parseSize(customSize.value);
  const props = { type: "number", min: "64", max: "16384", style: { width: 90 } } as const;
  return (
    <Flex align="center" gap="2">
      <TextField.Root
        {...props}
        id="res-w"
        aria-label="Width"
        value={w}
        onChangeCapture={(e) => {
          customSize.value = `${clamp(e.currentTarget.value, w)}x${h}`;
        }}
      />
      ×
      <TextField.Root
        {...props}
        id="res-h"
        aria-label="Height"
        value={h}
        onChangeCapture={(e) => {
          customSize.value = `${w}x${clamp(e.currentTarget.value, h)}`;
        }}
      />
    </Flex>
  );
}

const Background = () => (
  <Text as="label" size="2">
    <Flex align="center" gap="2">
      Background
      <input
        id="color-picker"
        className={styles.color}
        type="color"
        value={color.value}
        onInput={(e) => {
          color.value = e.currentTarget.value;
        }}
      />
    </Flex>
  </Text>
);

export const OutputControls = () => (
  <Flex align="center" gap="4" wrap="wrap" ml="auto">
    <Resolution />
    {resolution.value === "custom" && <CustomSize />}
    <Background />
  </Flex>
);
