// The batteries of a pair of earbuds and their case.

import { Badge, Flex } from "@radix-ui/themes";
import { batteryColor } from "../common";
import { BatteryIcon } from "../icons";

const Part = ({ label, part }: any) => (
  <Badge size="2" color={(part ? batteryColor(part.battery) : undefined) ?? "gray"}>
    {label}
    {part ? <BatteryIcon percent={part.battery} charging={part.charging} /> : " not seen"}
    {part && `${part.battery}%`}
  </Badge>
);

export const Parts = ({ parts }: any) => (
  <Flex gap="2" wrap="wrap">
    <Part label="Left" part={parts.left} />
    <Part label="Right" part={parts.right} />
    <Part label="Case" part={parts.case} />
  </Flex>
);
