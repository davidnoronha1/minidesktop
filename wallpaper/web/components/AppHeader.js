import { Button, Select, TitleBar, html } from "../ui/index.js";

export function AppHeader({
  title, subtitle, view, showRecursive, recursive, onRecursive,
  recents, onPickRecent, pending, onReopen, onOpenFile, onOpenFolder,
}) {
  const opensHere = view === "start" || view === "grid";
  return html`<${TitleBar} title=${title} titleId="header-title" subtitle=${subtitle} subtitleId="header-sub">
    <label id="recursive-wrap" class="toggle-chip" title="Include images in subfolders" hidden=${!showRecursive}>
      <input id="chk-recursive" type="checkbox" checked=${recursive} onChange=${(e) => onRecursive(e.target.checked)} />
      <span>Subfolders</span>
    </label>
    <span id="recent-wrap" class="control-group" hidden=${view !== "grid"}>
      <${Select} id="recent-select" aria-label="Recent folders" title="Recently opened folders" hidden=${recents.length === 0}
        options=${recents.map((r) => ({ value: String(r.id), label: r.name }))}
        onChange=${(id) => onPickRecent(recents.find((r) => String(r.id) === id))} />
      <${Button} id="btn-reopen" hidden=${!pending} onClick=${onReopen}>${pending ? `Reopen ${pending.name}` : "Reopen"}<//>
    </span>
    <${Button} id="btn-file" hidden=${!opensHere} onClick=${onOpenFile}>Select file…<//>
    <${Button} id="btn-open" variant="primary" hidden=${!opensHere} onClick=${onOpenFolder}>Open folder…<//>
  <//>`;
}
