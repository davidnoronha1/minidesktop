import { neutralButton } from "../../controlStyles";
import { Button, IconButton, Switch, Text } from "@radix-ui/themes";
import { Trash2 } from "lucide-preact";
import { call, state } from "../../../bar/src/common";
import { DeviceIcon } from "../icons";
import { Charge, Empty, Panel, Row, Section } from "./Panel";
import { Parts, partsOf } from "./Parts";

function Device({ device, busy }: any) {
  const { mac, name, icon, paired, connected, battery } = device;
  const parts = partsOf(device);
  const act = (action: string) => call("sysinfo.bluetooth_device", { action, mac });
  const primary = connected ? "disconnect" : paired ? "connect" : "pair";
  const status = busy === mac ? "Working…" : connected ? "Connected" : paired ? "Paired" : "Not paired";
  return (
    <>
      <Row icon={<DeviceIcon icon={icon} />} name={name} status={status}>
        {battery !== null && connected && !parts.length && <Charge percent={battery} />}
        {paired && !connected && (
          <IconButton
            size="1"
            {...neutralButton}
            title="Forget this device"
            disabled={Boolean(busy)}
            onClick={() => act("remove")}
          >
            <Trash2 />
          </IconButton>
        )}
        <Button
          size="1"
          variant={connected ? "soft" : "solid"}
          color={connected ? "gray" : undefined}
          disabled={Boolean(busy)}
          onClick={() => act(primary)}
        >
          {primary[0].toUpperCase() + primary.slice(1)}
        </Button>
      </Row>
      {connected && parts.length > 0 && <Parts parts={parts} />}
    </>
  );
}

function Devices({ list, busy, none }: any) {
  return list.length ? list.map((d: any) => <Device key={d.mac} device={d} busy={busy} />) : <Empty>{none}</Empty>;
}

export function Bluetooth() {
  const bt = state.bluetooth.value;
  if (!bt) return <Panel title="Bluetooth">{bt === null && <Empty>No Bluetooth adapter.</Empty>}</Panel>;
  const known = (d: any) => d.paired || d.connected;
  const power = (
    <Switch title="Bluetooth on/off" checked={bt.powered} onCheckedChange={(on) => call("sysinfo.bluetooth_power", on)} />
  );
  const scan = (
    <Button size="1" variant="soft" loading={bt.discovering} onClick={() => call("sysinfo.bluetooth_scan")}>
      Scan
    </Button>
  );
  return (
    <Panel title="Bluetooth" action={power}>
      {bt.failure && (
        <Text size="2" color="red">
          {bt.failure}
        </Text>
      )}
      {!bt.powered ? (
        <Empty>Bluetooth is off.</Empty>
      ) : (
        <>
          <Section title="My devices">
            <Devices list={bt.devices.filter(known)} busy={bt.busy} none="None paired yet." />
          </Section>
          <Section title="Nearby" action={scan}>
            <Devices
              list={bt.devices.filter((d: any) => !known(d))}
              busy={bt.busy}
              none={bt.discovering ? "Looking for devices…" : "Press Scan to find devices."}
            />
          </Section>
        </>
      )}
    </Panel>
  );
}
