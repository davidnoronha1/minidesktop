// Selects a part of a picture that fills the screen, usually one of the screen itself.

import { Button, Card, Flex, Text } from "@radix-ui/themes";
import { useState } from "preact/hooks";
import { accept, image } from "../../../dialog/src/app";
import type { Region } from "../../../record/src/region";
import { Picture } from "../../Picture";
import styles from "./AreaSelection.module.css";

/** `x,y WIDTHxHEIGHT` on the screen, as slurp prints it. */
function geometry({ x, y, width, height }: Region) {
  const [left, top] = [Math.round(x * innerWidth), Math.round(y * innerHeight)];
  return `${left},${top} ${Math.round((x + width) * innerWidth) - left}x${Math.round((y + height) * innerHeight) - top}`;
}

export function AreaSelection({ spec }: any) {
  const [region, setRegion] = useState<Region | null>(null);
  return (
    <form className={styles.screen} onSubmit={(e) => {
      e.preventDefault();
      accept([geometry(region ?? { x: 0, y: 0, width: 1, height: 1 })]);
    }}>
      <Picture region={region} onRegion={setRegion} size={{ width: innerWidth, height: innerHeight }}>
        <img src={image.value} alt="" draggable={false} />
      </Picture>
      <Card className={styles.hint} data-testid="buttons">
        <Flex align="center" gap="3">
          <Text size="2">{spec.text ?? "Drag over a part. Escape cancels."}</Text>
          <Button size="2">{region ? "Use this part" : "Use all of it"}</Button>
        </Flex>
      </Card>
    </form>
  );
}
