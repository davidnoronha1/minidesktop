import { cx } from "../cx";

export interface ProgressBarProps {
  value?: number;
  pulsate?: boolean;
  thin?: boolean;
  class?: string;
  "aria-label"?: string;
}

export function ProgressBar({ value = 0, pulsate = false, thin = false, class: extra, "aria-label": ariaLabel }: ProgressBarProps) {
  const pct = Math.max(0, Math.min(100, value));
  return (
    <div
      class={cx("ui-progress-track", thin && "ui-progress-track--thin", pulsate && "pulsate", extra)}
      role="progressbar"
      aria-label={ariaLabel}
      aria-valuemin={0}
      aria-valuemax={100}
      aria-valuenow={pulsate ? undefined : Math.round(pct)}
    >
      <div class="ui-progress-fill" style={pulsate ? undefined : { width: `${pct}%` }} />
    </div>
  );
}
