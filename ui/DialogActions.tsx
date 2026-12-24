import { Flex } from "@radix-ui/themes";
import type { ComponentProps } from "preact";

export function DialogActions(props: ComponentProps<typeof Flex>) {
  return <Flex justify="end" gap="2" wrap="wrap" {...props} />;
}
