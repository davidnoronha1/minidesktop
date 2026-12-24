// What the CPU panel adds when its readout is clicked: each core, clocks and temperature.

import { Flex, Grid, Text } from "@radix-ui/themes";
import { state } from "../../../bar/src/common";
import styles from "./Processor.module.css";

const ghz = (mhz: number) => `${(mhz / 1000).toFixed(2)} GHz`;
const words = (name: string) => name[0].toUpperCase() + name.slice(1).replaceAll("_", " ");

/** A box that fills up with the core's load. */
function Core({ core: { threads, mhz } }: any) {
  const used = Math.round(threads.reduce((sum: number, t: number) => sum + t, 0) / threads.length);
  return (
    <Flex
      direction="column"
      align="center"
      py="1"
      className={styles.core}
      style={{ "--used": used / 100 } as any}
      title={threads.map((t: number, i: number) => `Thread ${i + 1}: ${t}%`).join("\n")}
    >
      <Text size="2" weight="medium">
        {used}%
      </Text>
      {mhz !== null && <Text size="1">{ghz(mhz)}</Text>}
    </Flex>
  );
}

const Fact = ({ name, color, wide, children }: any) => (
  <Flex justify="between" gap="2" gridColumn={wide && "span 2"}>
    <Text size="1" color="gray">
      {name}
    </Text>
    <Text size="1" color={color} truncate>
      {children}
    </Text>
  </Flex>
);

export function Processor() {
  const cpu = state.processor.value;
  if (!cpu) return null;
  const { cores, base_mhz, max_mhz, boost, celsius, fan_rpm, profile } = cpu;
  const clocks = cores.map((core: any) => core.mhz).filter((mhz: number | null) => mhz !== null);
  return (
    <Flex direction="column" gap="3" px="3" pb="3" data-accent-color="blue" className={styles.processor}>
      <Grid columns="2" gapX="4" gapY="1">
        {celsius !== null && (
          <Fact name="Temperature" color={celsius >= 90 ? "red" : celsius >= 80 ? "amber" : undefined}>
            {Math.round(celsius)} °C
          </Fact>
        )}
        {fan_rpm !== null && <Fact name="Fan">{fan_rpm} rpm</Fact>}
        {clocks.length > 0 && <Fact name="Fastest now">{ghz(Math.max(...clocks))}</Fact>}
        {boost !== null && <Fact name="Boost">{boost ? "On" : "Off"}</Fact>}
        {base_mhz !== null && <Fact name="Base">{ghz(base_mhz)}</Fact>}
        {max_mhz !== null && <Fact name="Limit">{ghz(max_mhz)}</Fact>}
        {profile && <Fact wide name="Mode">{words(profile)}</Fact>}
      </Grid>
      <Grid columns="4" gap="1" flexShrink="0">
        {cores.map((core: any, i: number) => (
          <Core key={i} core={core} />
        ))}
      </Grid>
    </Flex>
  );
}
