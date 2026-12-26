import nyan from "./nyan.gif?inline";
import xmas from "./xmas.gif?inline";
import styles from "./RainbowCat.module.css";

export function RainbowCat({ christmas, onFinish }: { christmas: boolean; onFinish: () => void }) {
  return (
    <div class={styles.sky} aria-hidden="true">
      <div class={styles.flight} onAnimationEnd={onFinish}>
        <div class={styles.rainbow} />
        <img class={christmas ? styles.xmas : styles.nyan} src={christmas ? xmas : nyan} alt="" />
      </div>
    </div>
  );
}
