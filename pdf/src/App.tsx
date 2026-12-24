// What md-pdf draws around pdf.js's viewer.

import { ToolsButton } from "../../ui/ViewerControls";
import { activePage, toggleTools, toolsOpen } from "./pdfjs";
import { DesktopTheme } from "../../ui/DesktopTheme";
import { TitleBar, useEvent } from "@aerogel/ui";
import { AlertDialog, Button, Callout, Flex, IconButton } from "@radix-ui/themes";
import { ArrowLeft, ExternalLink, LucideProvider, X } from "lucide-preact";
import { useRef, useState } from "preact/hooks";
import { closeFile, openDropped } from "./open";
import { ExportMenu } from "./ExportMenu";
import { Toolbar } from "./Toolbar";
import { StartScreen } from "./StartScreen";
import { name, question, start, title, toast } from "./state";
import styles from "./App.module.css";

function ReaderControls() {
  const page = activePage.value;
  if (!page || start.value) return null;
  return (
    <>
      {toolsOpen.value && <ExportMenu />}
      <ToolsButton expanded={toolsOpen.value} toggle={toggleTools} />
    </>
  );
}

function LinkView() {
  const dialog = useRef<HTMLDialogElement>(null);
  const [url, setUrl] = useState<URL | null>(null);
  useEvent(document, "click", (event: MouseEvent) => {
    if (event.defaultPrevented || event.button || event.ctrlKey || event.metaKey || event.shiftKey || event.altKey) return;
    const link = event.target instanceof Element
      ? event.target.closest<HTMLAnchorElement>("#outerContainer a[rel~=nofollow][href]")
      : null;
    if (!link || !["http:", "https:"].includes(link.protocol)) return;
    event.preventDefault();
    setUrl(new URL(link.href));
    dialog.current?.showModal();
  });

  return (
    <dialog ref={dialog} className={styles.linkView} aria-label="Linked page" onClose={() => setUrl(null)}>
      {url && <>
        <Flex align="center" gap="3" p="2">
          <Button id="mdpdf-link-close" size="1" onClick={() => dialog.current?.close()}>
            <X /> Back to PDF
          </Button>
          <span className={styles.origin} title={url.href}>{url.origin}</span>
          <Button asChild size="1" color="gray" variant="soft">
            <a href={url.href} target="_blank" rel="noopener noreferrer" title="Open in browser">
              <ExternalLink /> Open in browser
            </a>
          </Button>
        </Flex>
        <iframe title="Linked page" src={url.href} sandbox="allow-scripts allow-forms allow-same-origin"
          referrerPolicy="no-referrer" />
      </>}
    </dialog>
  );
}

function DropTarget() {
  const [over, setOver] = useState(false);
  useEvent(window, "dragover", (e: DragEvent) => {
    if (!e.dataTransfer?.types.includes("Files") || e.dataTransfer.types.includes("downloadurl")) return;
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
      if (e.dataTransfer && !e.dataTransfer.types.includes("downloadurl")) openDropped(e.dataTransfer);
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
    <DesktopTheme style={{ minHeight: 0 }}>
      <LucideProvider size={16}>
        <TitleBar title={title.value} start={name.value && (
          <IconButton id="mdpdf-close-btn" size="1" variant="soft" color="gray"
            title="Close file" aria-label="Close file" onClick={closeFile}>
            <ArrowLeft />
          </IconButton>
        )}>
          <ReaderControls />
        </TitleBar>
        {toolsOpen.value && activePage.value && !start.value && <Toolbar />}
        <LinkView />
        <StartScreen />
        <DropTarget />
        <QuestionDialog container={container} />
        <Toast />
      </LucideProvider>
    </DesktopTheme>
  );
}
