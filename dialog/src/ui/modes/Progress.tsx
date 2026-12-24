import { Box, Button, Code, Flex, Progress as ProgressBar, ScrollArea, Spinner, Text } from "@radix-ui/themes";
import { signal } from "@aerogel/ui/signals";
import { ChevronDown, ChevronRight, Circle, CircleAlert, CircleCheck, CircleX } from "lucide-preact";
import { output, progress } from "../app";
import { CancelButton, Frame, Label } from "../Frame";

const icons: Record<string, any> = {
  waiting: <Circle />,
  running: <Spinner />,
  done: <CircleCheck />,
  warning: <CircleAlert />,
  failed: <CircleX />,
};
const colors: Record<string, any> = { waiting: "gray", running: "blue", done: "green", warning: "amber", failed: "red" };

const duration = (s: number) => (s < 60 ? `${s} s` : `${Math.floor(s / 60)} min ${s % 60} s`);

function Step({ step: { label, state, detail, seconds, log } }: any) {
  return (
    <Flex direction="column" gap="2" data-testid="step" data-state={state}>
      <Flex gap="3" align="center">
        <Text color={colors[state]} style={{ display: "flex", width: 16, justifyContent: "center" }}>
          {icons[state]}
        </Text>
        <Text size="2" weight="medium" color={state === "waiting" ? "gray" : undefined}>
          {label}
        </Text>
        <Text size="1" color="gray" truncate title={detail} style={{ flex: 1 }}>
          {detail}
        </Text>
        <Text size="1" color="gray" style={{ fontVariantNumeric: "tabular-nums" }}>
          {seconds != null && duration(seconds)}
        </Text>
      </Flex>
      {log && (
        <Code size="1" color="gray" style={{ whiteSpace: "pre-wrap", wordBreak: "break-word", padding: 8, userSelect: "text" }}>
          {log}
        </Code>
      )}
    </Flex>
  );
}

const showOutput = signal(false);

function Output() {
  const open = showOutput.value;
  return (
    <>
      <Button
        type="button"
        variant="ghost"
        color="gray"
        aria-expanded={open}
        style={{ alignSelf: "start", margin: 0, flexShrink: 0 }}
        onClick={() => (showOutput.value = !open)}
      >
        {open ? <ChevronDown /> : <ChevronRight />}
        {open ? "Hide output" : "Show output"}
      </Button>
      {open && (
        // Reversed, so that it stays at the end as lines are added, unless scrolled up.
        <Flex direction="column-reverse" data-testid="output" style={{ flex: "1 0 160px", overflow: "auto", background: "var(--gray-a3)", borderRadius: "var(--radius-2)" }}>
          <Box p="2" asChild>
            <Text as="div" size="1" style={{ fontFamily: "var(--code-font-family)", whiteSpace: "pre-wrap", wordBreak: "break-word", userSelect: "text" }}>
              {output.value.join("\n")}
            </Text>
          </Box>
        </Flex>
      )}
    </>
  );
}

export function Progress({ spec }: any) {
  const { percent, text, done, steps } = progress.value;
  return (
    <Frame
      buttons={
        <>
          {!spec.no_cancel && !(done && steps.length > 0) && <CancelButton />}
          <Button disabled={!done}>OK</Button>
        </>
      }
    >
      <Label data-testid="progress-text">{text ?? (spec.text || "Running...")}</Label>
      <ProgressBar value={spec.pulsate && !done ? undefined : percent} style={{ flexGrow: 0 }} />
      {steps.length > 0 && (
        <ScrollArea>
          <Flex direction="column" gap="3" py="1" pr="3">
            {steps.map((step: any) => (
              <Step key={step.step} step={step} />
            ))}
          </Flex>
        </ScrollArea>
      )}
      {output.value.length > 0 && <Output />}
    </Frame>
  );
}
