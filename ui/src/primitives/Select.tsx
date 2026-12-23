import type { JSX, SelectHTMLAttributes } from "preact";
import * as RadixSelect from "@radix-ui/react-select";
import { cx } from "../cx";

export interface SelectOption {
  value: string;
  label: string;
}

export interface SelectProps extends Omit<SelectHTMLAttributes<HTMLSelectElement>, "onChange" | "value" | "ref" | "role"> {
  options: SelectOption[];
  value?: string;
  onChange: (value: string) => void;
  disabled?: boolean;
}

/**
 * Accessible native <select> styled with design tokens.
 * Keeps native form/DOM semantics (e.g. direct `.value` assignment in E2E tests and OS menus).
 */
export function Select({ options, onChange, class: extra, className, ...props }: SelectProps) {
  return (
    <select
      class={cx(
        "ui-select",
        typeof extra === "string" ? extra : undefined,
        typeof className === "string" ? className : undefined,
      )}
      {...(props as SelectHTMLAttributes<HTMLSelectElement>)}
      onChange={(e) => onChange(e.currentTarget.value)}
    >
      {options.map((o) => (
        <option key={o.value} value={o.value}>
          {o.label}
        </option>
      ))}
    </select>
  );
}

export interface ListboxSelectOption {
  value: string;
  label: string;
  description?: string;
  leading?: JSX.Element;
}

export interface ListboxSelectProps {
  value: string;
  onChange: (value: string) => void;
  options: ListboxSelectOption[];
  trigger: JSX.Element;
  title?: string;
  sideOffset?: number;
  align?: "start" | "center" | "end";
  class?: string;
}

/**
 * Rich custom dropdown listbox powered by @radix-ui/react-select.
 * Provides full keyboard navigation, typeahead, aria-selected, Escape handling, and portaling.
 */
export function ListboxSelect({
  value,
  onChange,
  options,
  trigger,
  title,
  sideOffset = 6,
  align = "end",
  class: extra,
}: ListboxSelectProps) {
  return (
    <RadixSelect.Root value={value} onValueChange={onChange}>
      <RadixSelect.Trigger asChild>{trigger}</RadixSelect.Trigger>
      <RadixSelect.Portal>
        <RadixSelect.Content
          position="popper"
          sideOffset={sideOffset}
          align={align}
          className={cx("ui-popover", extra)}
        >
          <RadixSelect.Viewport style={{ padding: "4px" }}>
            {title && <div class="ui-listbox-title">{title}</div>}
            {options.map((opt) => (
              <RadixSelect.Item key={opt.value} value={opt.value} className="ui-listbox-item">
                <div style={{ display: "flex", alignItems: "center", gap: "10px", minWidth: 0, flex: 1 }}>
                  {opt.leading}
                  <div style={{ display: "flex", flexDirection: "column", minWidth: 0 }}>
                    <RadixSelect.ItemText>{opt.label}</RadixSelect.ItemText>
                    {opt.description && (
                      <span style={{ fontSize: "10px", color: "var(--subtle)", overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}>
                        {opt.description}
                      </span>
                    )}
                  </div>
                </div>
                <RadixSelect.ItemIndicator style={{ color: "var(--accent)", flexShrink: 0, marginLeft: "8px" }}>
                  ✓
                </RadixSelect.ItemIndicator>
              </RadixSelect.Item>
            ))}
          </RadixSelect.Viewport>
        </RadixSelect.Content>
      </RadixSelect.Portal>
    </RadixSelect.Root>
  );
}
