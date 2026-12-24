import { useEvent } from "@aerogel/ui";
import { Flex } from "@radix-ui/themes";
import { useRef, useState } from "preact/hooks";
import { openDropped } from "../open";
import styles from "./DropHint.module.css";

/** Takes files dropped anywhere on the page. */
export function DropHint() {
  const [over, setOver] = useState(false);
  const depth = useRef(0); // dragenter and dragleave come for every element passed.

  const onFiles = (type: string, handler: (e: DragEvent) => void) =>
    useEvent(window, type, (e: DragEvent) => {
      if (!e.dataTransfer?.types.includes("Files")) return;
      e.preventDefault();
      handler(e);
    });
  onFiles("dragenter", () => {
    depth.current += 1;
    setOver(true);
  });
  onFiles("dragover", (e) => {
    e.dataTransfer!.dropEffect = "copy";
  });
  onFiles("dragleave", () => {
    depth.current -= 1;
    setOver(depth.current > 0);
  });
  onFiles("drop", (e) => {
    depth.current = 0;
    setOver(false);
    openDropped(e.dataTransfer!);
  });

  return (
    <Flex id="drop-hint" className={styles.hint} align="center" justify="center" hidden={!over}>
      Drop to open
    </Flex>
  );
}
