import { DataList, Flex, Progress, Text } from "@radix-ui/themes";
import { state } from "../../../bar/src/common";
import { batteryColor } from "../batteryColor";
import { DeviceIcon } from "../icons";
import { Charge, Empty, Panel, Row, Section } from "./Panel";
import { Parts, partsOf } from "./Parts";

const duration = (minutes: number) => `${Math.floor(minutes / 60)} h ${String(minutes % 60).padStart(2, "0")} min`;
const fixed = (n: number | null, unit: string, digits = 1) => (n === null ? null : `${n.toFixed(digits)} ${unit}`);

function Details({ battery: b }: any) {
  const charging = b.status === "Charging";
  const rows: Array<[string, any]> = [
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
  return (
    <>
      <Flex align="center" justify="between">
        <Charge percent={b.percent} charging={charging} size="6" />
        <Text size="2" color="gray">
          {b.status}
        </Text>
      </Flex>
      <Progress value={b.percent} color={batteryColor(b.percent)} />
      <DataList.Root size="2" style={{ gap: "var(--space-1)" }}>
        {rows
          .filter(([, v]) => v !== null)
          .map(([k, v]) => (
            <DataList.Item key={k}>
              <DataList.Label>{k}</DataList.Label>
              <DataList.Value style={{ display: "block", textAlign: "right" }}>{v}</DataList.Value>
            </DataList.Item>
          ))}
      </DataList.Root>
    </>
  );
}

function BluetoothDevices() {
  const devices = state.bluetooth.value?.devices.filter((d: any) => d.connected && d.battery !== null) ?? [];
  if (!devices.length) return null;
  return (
    <Section title="Bluetooth devices">
      {devices.map((d: any) => {
        const parts = partsOf(d);
        return (
          <Flex key={d.mac} direction="column" gap="2">
            <Row icon={<DeviceIcon icon={d.icon} />} name={d.name}>
              {!parts.length && <Charge percent={d.battery} />}
            </Row>
            {parts.length > 0 && <Parts parts={parts} />}
          </Flex>
        );
      })}
    </Section>
  );
}

export function Battery() {
  const batteries = state.power.value;
  return (
    <Panel title="Battery">
      {batteries?.length === 0 && <Empty>No battery.</Empty>}
      {batteries?.map((b: any) => (
        <Details key={b.name} battery={b} />
      ))}
      <BluetoothDevices />
    </Panel>
  );
}
