import { Flex, IconButton, Text } from "@radix-ui/themes";
import { ChevronLeft, ChevronRight, Minus, Plus, SlidersHorizontal } from "lucide-preact";
import type { ComponentProps, Ref } from "preact";
import { neutralButton } from "./controlStyles";

export const viewerIcons = { previous: ChevronLeft, next: ChevronRight, zoomOut: Minus, zoomIn: Plus };

interface ToolButtonProps extends Omit<ComponentProps<typeof IconButton>, "children"> {
  icon: typeof ChevronLeft;
  label: string;
  active?: boolean;
}

export function ToolButton({ icon: Icon, label, active, ...props }: ToolButtonProps) {
  return (
    <IconButton
      size="1"
      variant={active ? "solid" : neutralButton.variant}
      color={active ? undefined : neutralButton.color}
      title={label}
      aria-label={label}
      {...props}
    >
      <Icon />
    </IconButton>
  );
}

export function ControlBar({
  elementRef, ...props
}: ComponentProps<typeof Flex> & { elementRef?: Ref<HTMLDivElement> }) {
  return <Flex ref={elementRef} className="md-control-bar" align="center" gap="2" px="3" py="2" wrap="wrap" {...props} />;
}

interface ViewerControlsProps {
  current: number;
  count: number;
  step: (by: 1 | -1) => void;
  expanded: boolean;
  toggle: () => void;
}

export function ViewerControls({ current, count, step, expanded, toggle }: ViewerControlsProps) {
  return (
    <>
      <ToolButton id="btn-prev" icon={viewerIcons.previous} label="Previous"
        variant="ghost" disabled={current <= 1} onClick={() => step(-1)} />
      <Text id="header-sub" size="1" color="gray" wrap="nowrap">{current} / {count}</Text>
      <ToolButton id="btn-next" icon={viewerIcons.next} label="Next"
        variant="ghost" disabled={current >= count} onClick={() => step(1)} />
      <ToolsButton expanded={expanded} toggle={toggle} />
    </>
  );
}

export function ToolsButton({ expanded, toggle }: Pick<ViewerControlsProps, "expanded" | "toggle">) {
  return (
    <ToolButton id="viewer-tools" icon={SlidersHorizontal} label="Tools"
      title={expanded ? "Hide tools" : "Show tools"} color={expanded ? undefined : neutralButton.color}
      aria-expanded={expanded} onClick={toggle} />
  );
}
