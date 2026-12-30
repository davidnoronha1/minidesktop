import styles from "./Backdrop.module.css";

/** Goes on the element that a Backdrop is in. */
export const behind = styles.behind;

/** A picture from backdrops/, behind screens that are otherwise empty. */
export const Backdrop = ({ image, opacity = 1 }: { image: string; opacity?: number }) => (
  <div className={styles.backdrop} style={{ backgroundImage: `url("${image}")`, "--opacity": opacity }} aria-hidden="true" />
);
