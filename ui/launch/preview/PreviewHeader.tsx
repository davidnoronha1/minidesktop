import { ExternalLink } from "lucide-preact";
import type { ComponentChildren } from "preact";
import { formatSize } from "../../format";
import styles from "./preview.module.css";

export interface PreviewHeaderInfo {
  name: string;
  path: string;
  size: number;
  mtimeMs: number;
  badge: string;
  updating: boolean;
  error?: string;
  onOpen: () => void;
}

function formatDate(ms: number): string {
  if (!ms) return "";
  try {
    return new Date(ms).toLocaleDateString(undefined, { year: "numeric", month: "short", day: "numeric" });
  } catch {
    return "";
  }
}

interface ShellProps {
  header: PreviewHeaderInfo;
  /** Extra concise info appended to the inline metadata (e.g. "49 lines", "1920×1080", "4×4"). */
  metaExtra?: string[];
  /** Contextual toolbar controls slotted right into the single header bar. */
  controls?: ComponentChildren;
  /** Show the uppercase kind/ext badge pill (off when controls/meta already name the format). */
  showBadge?: boolean;
  /** Hide date to make room for dense inline controls (e.g. PDF pagination + zoom). */
  compactMeta?: boolean;
  children: ComponentChildren;
}

export function PreviewShell({
  header,
  metaExtra,
  controls,
  showBadge = true,
  compactMeta = false,
  children,
}: ShellProps) {
  const parts: string[] = [];
  if (header.badge !== "folder") parts.push(formatSize(header.size));
  if (metaExtra?.length) {
    for (const part of metaExtra) if (part) parts.push(part);
  }
  if (!compactMeta) {
    const date = formatDate(header.mtimeMs);
    if (date) parts.push(date);
  }
  if (header.updating) parts.push("Updating…");

  return (
    <>
      <div class={styles.header}>
        <div class={styles.titleRow} title={header.path}>
          <span class={styles.fileName}>{header.name}</span>
          {parts.length > 0 && <span class={styles.meta}>{parts.join(" · ")}</span>}
        </div>
        <div class={styles.headerActions}>
          {controls}
          {showBadge && header.badge && <span class={styles.badge}>{header.badge}</span>}
          <button
            type="button"
            class={styles.openBtn}
            onPointerDown={(e) => e.preventDefault()}
            onClick={header.onOpen}
            title="Open with default app (Enter)"
          >
            <ExternalLink size={12} /> Open
          </button>
        </div>
      </div>
      <div class={styles.body} data-updating={header.updating ? "true" : undefined}>
        {children}
      </div>
      {header.error && <div class={styles.notice}>{header.error}</div>}
    </>
  );
}
