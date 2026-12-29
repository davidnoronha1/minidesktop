import type { ComponentChildren } from "preact";
import styles from "./Backdrop.module.css";

/** Goes on the element that a Backdrop is in. */
export const behind = styles.behind;

const still = matchMedia("(prefers-reduced-motion: reduce)").matches;

/** An animated background from bits/, for screens that are otherwise empty: it draws for as long as it is shown. */
export const Backdrop = ({ opacity, children }: { opacity: number; children: ComponentChildren }) =>
  still ? null : <div className={styles.backdrop} style={{ opacity }} aria-hidden="true">{children}</div>;
