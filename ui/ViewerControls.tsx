import { IconButton, Text } from "@radix-ui/themes";
import { ChevronLeft, ChevronRight, SlidersHorizontal } from "lucide-preact";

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
      <IconButton id="btn-prev" size="1" variant="ghost" color="gray" title="Previous"
        aria-label="Previous" disabled={current <= 1} onClick={() => step(-1)}>
        <ChevronLeft />
      </IconButton>
      <Text id="header-sub" size="1" color="gray" wrap="nowrap">{current} / {count}</Text>
      <IconButton id="btn-next" size="1" variant="ghost" color="gray" title="Next"
        aria-label="Next" disabled={current >= count} onClick={() => step(1)}>
        <ChevronRight />
      </IconButton>
      <ToolsButton expanded={expanded} toggle={toggle} />
    </>
  );
}

export function ToolsButton({ expanded, toggle }: Pick<ViewerControlsProps, "expanded" | "toggle">) {
  return (
    <IconButton id="viewer-tools" size="1" variant="soft" color={expanded ? undefined : "gray"}
      title={expanded ? "Hide tools" : "Show tools"} aria-label="Tools"
      aria-expanded={expanded} onClick={toggle}>
      <SlidersHorizontal />
    </IconButton>
  );
}
