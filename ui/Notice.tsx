import { Callout } from "@radix-ui/themes";
import type { ComponentProps } from "preact";

export function Notice({ children, ...props }: ComponentProps<typeof Callout.Root>) {
  return (
    <Callout.Root size="1" {...props}>
      <Callout.Text>{children}</Callout.Text>
    </Callout.Root>
  );
}
