// The parts the panels are built from.

import { Box, Flex, Heading, type SliderProps, Text } from "@radix-ui/themes";
import { useRef, useState } from "preact/hooks";
import { batteryColor } from "../batteryColor";
import { BatteryIcon } from "../icons";

export const Panel = ({ title, action, children }: any) => (
  <>
    <Flex justify="between" align="center" px="4" pt="3" pb="2">
      <Heading size="3">{title}</Heading>
      {action}
    </Flex>
    <Box px="4" pb="4" overflowY="auto">
      <Flex direction="column" gap="3">
        {children}
      </Flex>
    </Box>
  </>
);

export const Section = ({ title, action, children }: any) => (
  <Flex direction="column" gap="2">
    <Flex justify="between" align="center" minHeight="24px">
      <Text size="1" weight="medium" color="gray">
        {title}
      </Text>
      {action}
    </Flex>
    {children}
  </Flex>
);

export const Empty = ({ children }: any) => (
  <Text size="2" color="gray">
    {children}
  </Text>
);

export const Row = ({ icon, name, status, children }: any) => (
  <Flex align="center" gap="3" minHeight="32px">
    {icon}
    <Box flexGrow="1" minWidth="0">
      <Text as="div" size="2" truncate>
        {name}
      </Text>
      {status && (
        <Text as="div" size="1" color="gray" truncate>
          {status}
        </Text>
      )}
    </Box>
    {children}
  </Flex>
);

export const Charge = ({ percent, charging, size = "2" }: any) => (
  <Text size={size} color={batteryColor(percent)} asChild>
    <Flex align="center" gap="1">
      <BatteryIcon percent={percent} charging={charging} />
      {percent}%
    </Flex>
  </Text>
);

/** The value to draw, and the props for a Radix Slider: follows the drag, and reports at most every 60 ms. */
export function useSlider(value: number, min: number, max: number, onChange: (v: number) => void) {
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
  const slider: SliderProps = {
    min,
    max,
    value: [at],
    onValueChange: ([v]) => {
      setDrag(v);
      send(v);
    },
    onValueCommit: () => window.setTimeout(() => setDrag(null), 400),
    onWheel: (e) => {
      e.preventDefault();
      onChange(Math.min(max, Math.max(min, at + (e.deltaY < 0 ? 5 : -5))));
    },
  };
  return [at, slider] as const;
}
