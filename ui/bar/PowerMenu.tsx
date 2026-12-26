import { Lock, LogOut, Moon, Power, RotateCw, X } from "lucide-preact";
import { useLayoutEffect, useRef, useState } from "preact/hooks";
import { call } from "../../bar/src/common";
import bar from "./bar.module.css";
import styles from "./PowerMenu.module.css";

const actions = [
  { id: "lock", label: "Lock", icon: Lock, confirm: false },
  { id: "suspend", label: "Suspend", icon: Moon, confirm: false },
  { id: "logout", label: "Log out", icon: LogOut, confirm: true },
  { id: "reboot", label: "Restart", icon: RotateCw, confirm: true },
  { id: "poweroff", label: "Shut down", icon: Power, confirm: true },
] as const;

type Action = (typeof actions)[number];

export function PowerMenu() {
  const [pending, setPending] = useState<Action | null>(null);
  const menu = useRef<HTMLElement>(null);
  const closing = useRef(false);

  useLayoutEffect(() => {
    const buttons = Array.from(menu.current!.querySelectorAll("button"));
    buttons[0].focus();
    function keydown(e: KeyboardEvent) {
      if (e.key === "Escape") closeMenu();
      if (e.key === "Enter" && e.repeat) e.preventDefault();
      if (e.key !== "ArrowLeft" && e.key !== "ArrowRight") return;
      e.preventDefault();
      const i = buttons.indexOf(document.activeElement as HTMLButtonElement);
      const delta = e.key === "ArrowLeft" ? -1 : 1;
      buttons[(i + delta + buttons.length) % buttons.length].focus();
    }
    window.addEventListener("keydown", keydown);
    return () => window.removeEventListener("keydown", keydown);
  }, [pending]);

  async function closeMenu(action?: Action) {
    if (closing.current) return;
    closing.current = true;
    const el = menu.current!;
    el.inert = true;
    // Keep the stagger in reverse. Finished animations stop their clocks
    // at different times, so pad their final frames to the same playhead.
    const motion = el.getAnimations({ subtree: true }).filter((a) => a instanceof CSSAnimation);
    const elapsed = Math.max(0, ...motion.map((a) => Number(a.currentTime)));
    await Promise.allSettled(motion.map(async (animation) => {
      if (!animation.currentTime) {
        animation.pause();
        return;
      }
      if (animation.playState === "finished" && animation.effect) {
        animation.effect.updateTiming({ endDelay: elapsed - Number(animation.currentTime) });
        animation.currentTime = elapsed;
      }
      animation.updatePlaybackRate(-1.8);
      animation.play();
      await animation.finished;
    }));
    if (action) await call(`session.${action.id}`);
    window.close();
  }

  return (
    <main ref={menu} class={`${bar.bar} ${styles.menu}`} aria-label="Power menu"
      onClick={(e) => { if (e.target === e.currentTarget) closeMenu(); }}>
      {pending ? (
        <section class={styles.confirm} role="alertdialog" aria-label={pending.label}>
          <span>{pending.label}?</span>
          <span class={styles.warning}>Unsaved work may be lost.</span>
          <button class={bar.item} onClick={() => setPending(null)}>Cancel</button>
          <button class={`${bar.item} ${bar.crit}`} onClick={(e) => {
            if (e.detail <= 1) closeMenu(pending);
          }}>
            <pending.icon />
            {pending.label}
          </button>
        </section>
      ) : actions.map((action, index) => (
        <button
          key={action.id}
          data-action={action.id}
          class={`${bar.item} ${styles.choice} ${action.id === "poweroff" ? bar.danger : ""}`}
          aria-label={action.label}
          title={action.label}
          style={{ "--delay": `${(actions.length - 1 - index) * 25}ms` }}
          onMouseMove={(e) => e.currentTarget.focus()}
          onClick={() => action.confirm ? setPending(action) : closeMenu(action)}
        >
          <action.icon />
          <span>{action.label}</span>
        </button>
      ))}
      <span class={bar.sep} aria-hidden="true" />
      <button class={`${bar.item} ${bar.iconOnly} ${bar.subtle}`} aria-label="Close power menu"
        title="Close (Esc)" onClick={() => closeMenu()}>
        <X />
      </button>
    </main>
  );
}
