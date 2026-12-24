import { useEvent } from "@aerogel/ui";
import { Flex } from "@radix-ui/themes";
import { useRef, useState } from "preact/hooks";

function filesFrom(event: DragEvent) {
  const data = event.dataTransfer;
  return data?.types.includes("Files") && !data.types.includes("downloadurl") ? data : null;
}

export function FileDropTarget({
  onDrop, label = "Drop to open",
}: { onDrop: (data: DataTransfer) => void; label?: string }) {
  const [over, setOver] = useState(false);
  const depth = useRef(0);

  useEvent(window, "dragenter", (event: DragEvent) => {
    if (!filesFrom(event)) return;
    event.preventDefault();
    depth.current += 1;
    setOver(true);
  });

  useEvent(window, "dragover", (event: DragEvent) => {
    const data = filesFrom(event);
    if (!data) return;
    event.preventDefault();
    data.dropEffect = "copy";
    setOver(true);
  });

  useEvent(window, "dragleave", (event: DragEvent) => {
    if (!filesFrom(event)) return;
    depth.current = Math.max(0, depth.current - 1);
    setOver(depth.current > 0);
  });

  // Consume the file drop before an embedded viewer such as PDF.js can open it again.
  useEvent(window, "drop", (event: DragEvent) => {
    depth.current = 0;
    setOver(false);
    const data = filesFrom(event);
    if (!data && !event.dataTransfer?.types.includes("downloadurl")) return;
    event.preventDefault();
    event.stopPropagation();
    if (data) onDrop(data);
  }, true);

  return (
    <Flex id="drop-hint" className="md-file-drop" align="center" justify="center" hidden={!over}>
      {label}
    </Flex>
  );
}
