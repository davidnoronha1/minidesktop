// What every dialog is made of: its content, with buttons at the bottom right.

import { neutralButton } from "../controlStyles";
import { Button, Flex, Text } from "@radix-ui/themes";
import type { ComponentChildren } from "preact";
import { DialogActions } from "../DialogActions";
import { accept, cancel } from "../../dialog/src/app";

interface FrameProps {
  children?: ComponentChildren;
  buttons?: ComponentChildren;
  values?: (form: FormData) => string[];
  showCancel?: boolean;
  disabled?: boolean;
}

/** A form: a submit button or Enter answers with `values`, by default none. */
export function Frame({ children, buttons, values = () => [], showCancel, disabled }: FrameProps) {
  return (
    <Flex direction="column" gap="3" p="4" flexGrow="1" minHeight="0" asChild>
      <form onSubmit={(e) => {
        e.preventDefault();
        accept(values(new FormData(e.currentTarget)));
      }}>
        <Flex direction="column" gap="3" flexGrow="1" minHeight="0">
          {children}
        </Flex>
        <DialogActions data-testid="buttons">
          {buttons ?? (
            <>
              {showCancel && <CancelButton />}
              <Button disabled={disabled}>OK</Button>
            </>
          )}
        </DialogActions>
      </form>
    </Flex>
  );
}

export const CancelButton = ({ children = "Cancel" }: any) => (
  <Button type="button" {...neutralButton} onClick={cancel}>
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
