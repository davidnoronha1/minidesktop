import type { ComponentChildren } from "preact";
import { cx } from "../cx";

export interface ToolbarProps {
  children?: ComponentChildren;
  class?: string;
}

export function Toolbar({ children, class: extra }: ToolbarProps) {
  return <div class={cx("ui-toolbar", extra)}>{children}</div>;
}
