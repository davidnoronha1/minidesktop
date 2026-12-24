import { TextField } from "@radix-ui/themes";
import { focus, Frame, Label } from "../Frame";

export function Entry({ spec }: any) {
  const isPassword = spec.mode === "password";
  const label = spec.text ?? (isPassword ? "Type your password" : "");
  return (
    <Frame showCancel values={(form) => [String(form.get("value") ?? "")]}>
      {label && <Label>{label}</Label>}
      <TextField.Root
        ref={focus}
        name="value"
        type={isPassword || spec.hide_text ? "password" : "text"}
        defaultValue={isPassword ? "" : spec.entry_text}
        autoComplete="off"
      />
    </Frame>
  );
}
