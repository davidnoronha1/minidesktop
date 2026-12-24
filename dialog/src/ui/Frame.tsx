// What every dialog is made of: its content, with buttons at the bottom right.

import { Button, Flex, Text } from "@radix-ui/themes";
import { accept, cancel } from "./app";

/** A form: a submit button or Enter answers with `values`, by default none. */
export function Frame({ children, buttons, values = () => [] }: any) {
  const submit = (e: any) => {
    e.preventDefault();
    accept(values(new FormData(e.currentTarget)));
  };
  return (
    <Flex direction="column" gap="3" p="4" flexGrow="1" minHeight="0" asChild>
      <form onSubmit={submit}>
        <Flex direction="column" gap="3" flexGrow="1" minHeight="0">
          {children}
        </Flex>
        <Flex justify="end" gap="2" data-testid="buttons">
          {buttons}
        </Flex>
      </form>
    </Flex>
  );
}

export const CancelButton = ({ children = "Cancel" }: any) => (
  <Button type="button" variant="soft" color="gray" onClick={cancel}>
    {children}
  </Button>
);

export const Label = (props: any) => (
  <Text as="p" size="2" style={{ whiteSpace: "pre-wrap", wordBreak: "break-word", userSelect: "text" }} {...props} />
);

/** For `ref`: focuses the input when it appears, with the cursor at the end. */
export function focus(input: HTMLInputElement | null) {
  input?.focus();
  input?.setSelectionRange(input.value.length, input.value.length);
}
