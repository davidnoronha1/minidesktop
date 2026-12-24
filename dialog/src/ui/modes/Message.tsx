import { Button, Flex, Text } from "@radix-ui/themes";
import { CircleQuestionMark, CircleX, Info, TriangleExclamationPoint } from "lucide-preact";
import { CancelButton, Frame, Label } from "../Frame";

const icons: Record<string, any> = {
  info: <Info />,
  question: <CircleQuestionMark />,
  warning: <TriangleExclamationPoint />,
  err: <CircleX />,
};
const colors: Record<string, any> = { warning: "amber", err: "red" };

// GTK's labels mark the shortcut key with an underscore.
const stripMnemonic = (s: string) => s.replace(/_/g, "");

function QuestionButtons({ spec }: any) {
  return (
    <>
      <CancelButton>{stripMnemonic(spec.cancel_label || "No")}</CancelButton>
      <Button>{stripMnemonic(spec.ok_label || "Yes")}</Button>
    </>
  );
}

export function Message({ spec }: any) {
  return (
    <Frame buttons={spec.mode === "question" ? <QuestionButtons spec={spec} /> : <Button>OK</Button>}>
      <Flex gap="3">
        <Text color={colors[spec.mode] ?? "blue"}>{icons[spec.mode]}</Text>
        <Label>{spec.text}</Label>
      </Flex>
    </Frame>
  );
}
