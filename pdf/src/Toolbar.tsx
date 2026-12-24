import { Button, DropdownMenu, Flex, IconButton, Separator, Text, TextField } from "@radix-ui/themes";
import {
  ChevronLeft, ChevronRight, Ellipsis, FileCheck, Highlighter, ImagePlus, MessageSquare,
  Minus, PanelLeft, PenLine, Plus, Printer, Save, Search, Signature, Type,
} from "lucide-preact";
import { useLayoutEffect, useRef, useState } from "preact/hooks";
import { activePage, app } from "./pdfjs";

const actions = {
  viewsManagerToggleButton: [PanelLeft, "Pages and outline"],
  viewFindButton: [Search, "Find"],
  previous: [ChevronLeft, "Previous page"],
  next: [ChevronRight, "Next page"],
  zoomOutButton: [Minus, "Zoom out"],
  zoomInButton: [Plus, "Zoom in"],
  signaturePropertiesButton: [FileCheck, "Signature details"],
  editorCommentButton: [MessageSquare, "Comments"],
  editorSignatureButton: [Signature, "Sign"],
  editorHighlightButton: [Highlighter, "Highlight"],
  editorFreeTextButton: [Type, "Add text"],
  editorInkButton: [PenLine, "Draw"],
  editorStampButton: [ImagePlus, "Add image"],
  printButton: [Printer, "Print"],
  downloadButton: [Save, "Save"],
  secondaryToolbarToggleButton: [Ellipsis, "More options"],
} as const;

type ActionId = keyof typeof actions;

// Forward to PDF.js so shortcuts, editor settings and document permissions
// stay in sync with the visible controls.
function Action({ id }: { id: ActionId }) {
  const target = document.getElementById(id) as HTMLButtonElement;
  if (!target || target.closest("[hidden], .hidden")) return null;
  const [Icon, label] = actions[id];
  const expanded = target.getAttribute("aria-expanded");
  const active = expanded === "true" || target.classList.contains("toggled");
  return (
    <IconButton id={`mdpdf-${id}`} size="1" variant={active ? "solid" : "soft"}
      color={active ? undefined : "gray"} disabled={target.disabled}
      title={target.title || label} aria-label={label}
      aria-controls={target.getAttribute("aria-controls") || undefined}
      aria-expanded={expanded === null ? undefined : expanded === "true"}
      onClick={(event) => {
        // Only the forwarded click should reach PDF.js’s outside-click listeners.
        event.stopPropagation();
        target.click();
      }}>
      <Icon />
    </IconButton>
  );
}

function PageField() {
  const page = activePage.value!;
  const label = app.pdfViewer.currentPageLabel || String(page.number);
  const commit = (input: HTMLInputElement) => {
    const value = input.value.trim();
    if (value && value !== label) app.pdfLinkService.goToPage(value);
    input.value = app.pdfViewer.currentPageLabel || String(app.pdfViewer.currentPageNumber);
  };
  return (
    <Flex align="center" gap="1">
      <Action id="previous" />
      <TextField.Root id="mdpdf-page" aria-label="Page" size="1" value={label}
        style={{ width: 52 }} onFocus={(e) => e.currentTarget.select()}
        onBlur={(e) => commit(e.currentTarget)}
        onKeyDown={(e) => {
          if (e.key === "Escape") e.currentTarget.value = label;
          if (e.key === "Enter" || e.key === "Escape") {
            e.stopPropagation();
            e.currentTarget.blur();
          }
        }} />
      <Text size="1" color="gray" wrap="nowrap">/ {page.count}</Text>
      <Action id="next" />
    </Flex>
  );
}

const scales = [
  ["auto", "Automatic"], ["page-fit", "Fit page"], ["page-width", "Fit width"],
  ["page-actual", "Actual size"], ...[50, 75, 100, 125, 150, 200, 300, 400].map(n => [String(n / 100), n + "%"]),
];

function Zoom() {
  const viewer = app.pdfViewer;
  return (
    <Flex align="center" gap="1">
      <Action id="zoomOutButton" />
      <DropdownMenu.Root>
        <DropdownMenu.Trigger>
          <Button id="mdpdf-zoom" size="1" color="gray" variant="soft" title="Zoom">
            {Math.round(viewer.currentScale * 100)}% <DropdownMenu.TriggerIcon />
          </Button>
        </DropdownMenu.Trigger>
        <DropdownMenu.Content size="1">
          {scales.map(([scale, label]) => (
            <DropdownMenu.Item key={scale} onSelect={() => (viewer.currentScaleValue = scale)}>
              {label}
            </DropdownMenu.Item>
          ))}
        </DropdownMenu.Content>
      </DropdownMenu.Root>
      <Action id="zoomInButton" />
    </Flex>
  );
}

export function Toolbar() {
  const row = useRef<HTMLDivElement>(null);
  const [, refresh] = useState(0);
  useLayoutEffect(() => {
    const update = () => refresh(n => n + 1);
    const observer = new MutationObserver(update);
    observer.observe(document.getElementById("toolbarViewer")!, {
      subtree: true, attributeFilter: ["aria-expanded", "hidden", "disabled", "class"],
    });
    app.eventBus.on("scalechanging", update);
    // Let the controls wrap on small windows without covering the first page.
    const container = document.getElementById("mainContainer")!;
    const resize = new ResizeObserver(() => {
      container.style.setProperty("--toolbar-height", row.current!.offsetHeight + "px");
    });
    resize.observe(row.current!);
    return () => {
      observer.disconnect();
      app.eventBus.off("scalechanging", update);
      resize.disconnect();
      container.style.removeProperty("--toolbar-height");
    };
  }, []);
  return (
    <Flex id="mdpdf-actions" ref={row} align="center" wrap="wrap" gap="3" px="3" py="2" role="group" aria-label="PDF tools">
      <Flex gap="1">
        <Action id="viewsManagerToggleButton" />
        <Action id="viewFindButton" />
      </Flex>
      <PageField />
      <Zoom />
      <Flex gap="1" ml="auto" align="center">
        <Action id="signaturePropertiesButton" />
        <Action id="editorCommentButton" />
        <Action id="editorHighlightButton" />
        <Action id="editorFreeTextButton" />
        <Action id="editorInkButton" />
        <Action id="editorStampButton" />
        <Action id="editorSignatureButton" />
      </Flex>
      <Flex gap="1" align="center">
        <Separator orientation="vertical" mr="1" />
        <Action id="printButton" />
        <Action id="downloadButton" />
        <Action id="secondaryToolbarToggleButton" />
      </Flex>
    </Flex>
  );
}
