import { Button, Select, TitleBar } from "@aerogel/ui";
import styles from "./AppHeader.module.css";

export function AppHeader({
  title,
  subtitle,
  view,
  showRecursive,
  recursive,
  onRecursive,
  recents,
  onPickRecent,
  pending,
  onReopen,
  onOpenFile,
  onOpenFolder,
}: any) {
  const opensHere = view === "start" || view === "grid";
  return (
    <TitleBar title={title} titleId="header-title" subtitle={subtitle} subtitleId="header-sub">
      <label
        id="recursive-wrap"
        class={styles.toggle}
        title="Include images in subfolders"
        hidden={!showRecursive}
      >
        <input
          id="chk-recursive"
          type="checkbox"
          checked={recursive}
          onChange={(e) => onRecursive(e.currentTarget.checked)}
        />
        <span>Subfolders</span>
      </label>
      <span id="recent-wrap" hidden={view !== "grid"}>
        <Select
          id="recent-select"
          aria-label="Recent folders"
          title="Recently opened folders"
          hidden={recents.length === 0}
          options={recents.map((r: any) => ({ value: String(r.id), label: r.name }))}
          onChange={(id) => onPickRecent(recents.find((r: any) => String(r.id) === id))}
        />
        <Button id="btn-reopen" hidden={!pending} onClick={onReopen}>
          {pending ? `Reopen ${pending.name}` : "Reopen"}
        </Button>
      </span>
      <Button id="btn-file" hidden={!opensHere} onClick={onOpenFile}>
        Select file…
      </Button>
      <Button id="btn-open" variant="primary" hidden={!opensHere} onClick={onOpenFolder}>
        Open folder…
      </Button>
    </TitleBar>
  );
}
