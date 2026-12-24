import { Flex } from "@radix-ui/themes";
import type { ComponentChildren } from "preact";
import { view, type ViewName } from "../state";
import styles from "./View.module.css";

/** One of the app's full-page views, of which one is shown at a time. */
export const View = ({ name, children }: { name: ViewName; children: ComponentChildren }) => (
  <main id={`view-${name}`} className={styles.view} hidden={view.value !== name}>
    {children}
  </main>
);

/** The row of controls at the top of a view. */
export const ViewBar = ({ children }: { children: ComponentChildren }) => (
  <Flex className={styles.bar} align="center" gap="2" px="3" py="2" wrap="wrap">
    {children}
  </Flex>
);
