import { Button, Progress as ProgressBar } from "@radix-ui/themes";
import { progress } from "../app";
import { CancelButton, Frame, Label } from "../Frame";

export function Progress({ spec }: any) {
  const { percent, text, done } = progress.value;
  return (
    <Frame
      buttons={
        <>
          {!spec.no_cancel && <CancelButton />}
          <Button disabled={!done}>OK</Button>
        </>
      }
    >
      <Label data-testid="progress-text">{text ?? (spec.text || "Running...")}</Label>
      <ProgressBar value={spec.pulsate && !done ? undefined : percent} style={{ flexGrow: 0 }} />
    </Frame>
  );
}
