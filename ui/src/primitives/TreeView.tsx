import type { ComponentChildren } from "preact";
import { cx } from "../cx";

export interface TreeBranchProps {
  label: ComponentChildren;
  expanded: boolean;
  onToggle: () => void;
  onClick?: () => void;
  selected?: boolean;
  badge?: ComponentChildren;
  children?: ComponentChildren;
  class?: string;
}

/** Generic expandable tree branch primitive; apps pass their own child rendering. */
export function TreeBranch({
  label,
  expanded,
  onToggle,
  onClick,
  selected = false,
  badge,
  children,
  class: extra,
}: TreeBranchProps) {
  return (
    <div class={cx("ui-tree-branch", extra)}>
      <button
        type="button"
        class={cx("ui-tree-row", selected && "ui-tree-row--selected")}
        aria-expanded={expanded}
        onClick={() => {
          onToggle();
          onClick?.();
        }}
      >
        <span class={cx("ui-tree-chevron", expanded && "ui-tree-chevron--open")} aria-hidden="true">
          ▶
        </span>
        <span style={{ flex: 1, minWidth: 0, overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}>
          {label}
        </span>
        {badge !== undefined && badge !== null && badge}
      </button>
      {expanded && <div class="ui-tree-children">{children}</div>}
    </div>
  );
}
