// What md-pdf draws around pdf.js's viewer.

import { neutralButton } from "../controlStyles";
import { FileDropTarget } from "../FileDropTarget";
import { DialogActions } from "../DialogActions";
import { ToolButton, ToolsButton } from "../ViewerControls";
import { activePage, toggleTools, toolsOpen } from "../../pdf/src/pdfjs";
import { DesktopTheme } from "../DesktopTheme";
import { TitleBar, useEvent } from "@aerogel/ui";
import { AlertDialog, Button, Flex } from "@radix-ui/themes";
import { Notice } from "../Notice";
import { ArrowLeft, ExternalLink, X } from "lucide-preact";
import { useRef, useState } from "preact/hooks";
import { closeFile, openDropped } from "../../pdf/src/open";
import { ExportMenu } from "./ExportMenu";
import { Toolbar } from "./Toolbar";
import { StartScreen } from "./StartScreen";
import { name, question, start, title, toast } from "../../pdf/src/state";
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
          <Button asChild size="1" {...neutralButton}>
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

function QuestionDialog({ container }: { container: HTMLElement }) {
  if (!question.value) return null;
  const { title, message, answers, answer } = question.value;
  return (
    <AlertDialog.Root open onOpenChange={() => answer("")}>
      <AlertDialog.Content container={container} maxWidth="480px">
        <AlertDialog.Title size="4">{title}</AlertDialog.Title>
        <AlertDialog.Description size="2">{message}</AlertDialog.Description>
        <DialogActions mt="4">
          <AlertDialog.Cancel>
            <Button {...neutralButton}>
              Cancel
            </Button>
          </AlertDialog.Cancel>
          {answers.map((label, i) => (
            <Button key={label} variant={i === answers.length - 1 ? "solid" : "soft"} onClick={() => answer(label)}>
              {label}
            </Button>
          ))}
        </DialogActions>
      </AlertDialog.Content>
    </AlertDialog.Root>
  );
}

function Toast() {
  if (!toast.value) return null;
  return (
    <Notice
      id="mdpdf-toast"
      className={styles.toast}
      variant="surface"
      role="status"
      color={toast.value.isError ? "red" : "green"}
    >
      {toast.value.message}
    </Notice>
  );
}

export function App({ container }: { container: HTMLElement }) {
  return (
    <DesktopTheme nativeControls style={{ minHeight: 0 }}>
      <TitleBar title={title.value} start={name.value && (
        <ToolButton id="mdpdf-close-btn" icon={ArrowLeft} label="Close file" onClick={closeFile} />
      )}>
        <ReaderControls />
      </TitleBar>
      {toolsOpen.value && activePage.value && !start.value && <Toolbar />}
      <LinkView />
      <StartScreen />
      <FileDropTarget label="Drop PDF to open" onDrop={openDropped} />
      <QuestionDialog container={container} />
      <Toast />
    </DesktopTheme>
  );
}
