import { Text } from "@radix-ui/themes";
import { state } from "../../../bar/src/common";
import { ComputerIcon } from "../icons";
import { Empty, Panel, Row, Section } from "./Panel";

const statuses: Record<string, string> = {
  Running: "Connected",
  Starting: "Connecting…",
  Stopped: "Disconnected",
  NeedsLogin: "Not logged in",
  NeedsMachineAuth: "Waiting for approval",
};

export function Tailscale() {
  const tailscale = state.tailscale.value;
  if (!tailscale) return null;
  const { connected, status, name, address, network, devices, offline } = tailscale;
  return (
    <Panel
      title="Tailscale"
      action={
        <Text size="2" color={connected ? "green" : "gray"}>
          {status ? (statuses[status] ?? status) : "Not running"}
        </Text>
      }
    >
      {connected && (
        <>
          <Section title="This computer">
            <Row icon={<ComputerIcon os="linux" />} name={name} status={network}>
              <Text size="1" color="gray">
                {address}
              </Text>
            </Row>
          </Section>
          <Section
            title="Connected devices"
            action={
              offline > 0 && (
                <Text size="1" color="gray">
                  {offline} offline
                </Text>
              )
            }
          >
            {devices.map((device: any) => (
              <Row
                key={device.name}
                icon={<ComputerIcon os={device.os} />}
                name={device.name}
                status={device.exit_node ? "Exit node in use" : undefined}
              >
                <Text size="1" color="gray">
                  {device.address}
                </Text>
              </Row>
            ))}
            {!devices.length && <Empty>No other device is connected.</Empty>}
          </Section>
        </>
      )}
      {!connected && <Empty>{status ? "Run tailscale up to connect." : "Its service, tailscaled, isn't running."}</Empty>}
    </Panel>
  );
}
