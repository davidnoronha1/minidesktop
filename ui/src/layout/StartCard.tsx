import type { ComponentChildren } from "preact";
import { cx } from "../cx";

export interface StartCardProps {
  title: string;
  titleId?: string;
  subtitle?: string;
  icon?: ComponentChildren;
  actions?: ComponentChildren;
  children?: ComponentChildren;
  recents?: ComponentChildren;
  recentsTitle?: string;
  error?: ComponentChildren;
  class?: string;
}

/** Shared entry/start screen card pattern used by diskspace, md-wallpaper, and md-pdf. */
export function StartCard({
  title,
  titleId,
  subtitle,
  icon,
  actions,
  children,
  recents,
  recentsTitle = "Recent",
  error,
  class: extra,
}: StartCardProps) {
  return (
    <section class={cx("ui-start-card", extra)} aria-labelledby={titleId}>
      <div class="ui-start-card__header">
        {icon}
        <div>
          <h1 id={titleId} class="ui-start-card__title">
            {title}
          </h1>
          {subtitle && <p class="ui-start-card__subtitle">{subtitle}</p>}
        </div>
      </div>
      {actions && <div class="ui-start-card__actions">{actions}</div>}
      {children}
      {recents && (
        <div class="ui-start-card__recents">
          <h2 class="ui-start-card__recents-title">{recentsTitle}</h2>
          {recents}
        </div>
      )}
      {error}
    </section>
  );
}
