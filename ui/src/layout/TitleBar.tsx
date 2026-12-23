import type { ComponentChildren } from "preact";
import { cx } from "../cx";
import { Button } from "../primitives/Button";

export interface TitleBarProps {
  title: string;
  titleId?: string;
  subtitle?: string;
  subtitleId?: string;
  start?: ComponentChildren;
  children?: ComponentChildren;
  onClose?: () => void;
  class?: string;
}

/**
 * The client-side title bar. The apps draw it because compositors such as niri with
 * `prefer-no-csd` leave app windows without one. `onClose` defaults to closing the window.
 */
export function TitleBar({ title, titleId, subtitle, subtitleId, start, children, onClose, class: extra }: TitleBarProps) {
  return (
    <header class={cx("ui-titlebar", extra)}>
      {start}
      <div class="ui-title">
        <span id={titleId} class="ui-title-main" title={title}>
          {title}
        </span>
        {subtitle && (
          <span id={subtitleId} class="ui-title-sub">
            {subtitle}
          </span>
        )}
      </div>
      <div class="ui-titlebar-controls">
        {children}
        <Button
          variant="ghost"
          class="ui-window-close"
          title="Close window"
          aria-label="Close window"
          onClick={onClose || (() => window.close())}
        >
          ✕
        </Button>
      </div>
    </header>
  );
}
