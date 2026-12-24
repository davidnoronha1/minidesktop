// The batteries of a pair of earbuds and their case.

import { Badge, Grid } from "@radix-ui/themes";
import { Zap } from "lucide-preact";
import { batteryColor } from "../batteryColor";

/** The parts of a device that report a charge, as [label, part] pairs. */
export const partsOf = ({ parts }: any): Array<[string, any]> =>
  [["Left", parts?.left], ["Right", parts?.right], ["Case", parts?.case]].filter(([, part]) => part) as any;

export const Parts = ({ parts }: { parts: Array<[string, any]> }) => (
  <Grid columns={String(parts.length)} gap="2">
    {parts.map(([label, { battery, charging }]) => (
      <Badge key={label} size="2" color={batteryColor(battery) ?? "gray"} style={{ justifyContent: "center" }}>
        {label} {battery}%{charging && <Zap aria-label="Charging" />}
      </Badge>
    ))}
  </Grid>
);
