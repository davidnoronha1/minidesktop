// What md-pdf draws around pdf.js's viewer.

import { AppTheme, TitleBar, useEvent } from "@aerogel/ui";
import { AlertDialog, Button, Callout, Flex } from "@radix-ui/themes";
import { ArrowLeft, LucideProvider } from "lucide-preact";
import { useState } from "preact/hooks";
import { closeFile, openDropped } from "./open";
import { StartScreen } from "./StartScreen";
import { name, question, title, toast } from "./state";
import styles from "./App.module.css";

const CloseFile = () => (
  <Button id="mdpdf-close-btn" size="1" variant="soft" color="gray" title="Close file" onClick={closeFile}>
    <ArrowLeft />
    Close file
  </Button>
);

function DropTarget() {
  const [over, setOver] = useState(false);
  useEvent(window, "dragover", (e: DragEvent) => {
    e.preventDefault();
    setOver(true);
  });
  useEvent(window, "dragleave", (e: DragEvent) => e.relatedTarget === null && setOver(false));
  // Captured, because pdf.js has a drop handler of its own.
  useEvent(
    window,
    "drop",
    (e: DragEvent) => {
      e.preventDefault();
      e.stopPropagation();
      setOver(false);
      openDropped(e.dataTransfer!);
    },
    true,
  );
  if (!over) return null;
  return (
    <Flex className={styles.dropTarget} align="center" justify="center">
      Drop PDF to open
    </Flex>
  );
}

function QuestionDialog({ container }: { container: HTMLElement }) {
  if (!question.value) return null;
  const { title, message, answers, answer } = question.value;
  return (
    <AlertDialog.Root open onOpenChange={() => answer("")}>
      <AlertDialog.Content container={container} maxWidth="480px">
        <AlertDialog.Title size="4">{title}</AlertDialog.Title>
        <AlertDialog.Description size="2">{message}</AlertDialog.Description>
        <Flex gap="2" mt="4" justify="end" wrap="wrap">
          <AlertDialog.Cancel>
            <Button variant="soft" color="gray">
              Cancel
            </Button>
          </AlertDialog.Cancel>
          {answers.map((label, i) => (
            <Button key={label} variant={i === answers.length - 1 ? "solid" : "soft"} onClick={() => answer(label)}>
              {label}
            </Button>
          ))}
        </Flex>
      </AlertDialog.Content>
    </AlertDialog.Root>
  );
}

function Toast() {
  if (!toast.value) return null;
  return (
    <Callout.Root
      id="mdpdf-toast"
      className={styles.toast}
      size="1"
      variant="surface"
      role="status"
      color={toast.value.isError ? "red" : "green"}
    >
      <Callout.Text>{toast.value.message}</Callout.Text>
    </Callout.Root>
  );
}

export function App({ container }: { container: HTMLElement }) {
  return (
    <AppTheme style={{ minHeight: 0 }}>
      <LucideProvider size={16}>
        <TitleBar title={title.value} start={name.value && <CloseFile />} />
        <StartScreen />
        <DropTarget />
        <QuestionDialog container={container} />
        <Toast />
      </LucideProvider>
    </AppTheme>
  );
}
