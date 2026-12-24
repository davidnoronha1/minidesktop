import type { ComponentChildren } from "preact";
import { view, type ViewName } from "../../../image-viewer/src/state";
import styles from "./View.module.css";
/** One of the app's full-page views, of which one is shown at a time. */
export const View = ({ name, children }: { name: ViewName; children: ComponentChildren }) => (
  <main id={`view-${name}`} className={styles.view} hidden={view.value !== name}>
    {children}
  </main>
);
