import { cx } from "@aerogel/ui";
import type { ComponentChildren, Ref } from "preact";
import { forwardRef } from "preact/compat";
import styles from "./View.module.css";

export interface ViewProps {
  id: string;
  active: boolean;
  class?: string;
  children: ComponentChildren;
}

/** One of the app's full-page views, of which one is shown at a time. */
export const View = forwardRef<HTMLElement, ViewProps>(function View({ id, active, class: extra, children }, ref) {
  return (
    <main id={id} ref={ref as Ref<HTMLElement>} class={cx(styles.view, extra)} hidden={!active}>
      {children}
    </main>
  );
});

/** The row of controls at the top of a view. */
export function ViewBar({ children }: { children: ComponentChildren }) {
  return <div class={styles.bar}>{children}</div>;
}
