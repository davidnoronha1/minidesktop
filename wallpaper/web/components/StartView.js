import { Button, html, useRef } from "../ui/index.js";

export function StartView({ active, recents, status, onOpenFile, onOpenFolder, onOpenRecent, onInputFolder }) {
  const input = useRef(null);
  const chooseFolder = (e) => {
    onInputFolder(e.target.files);
    e.target.value = ""; // let the same folder be picked again
  };
  return html`<main id="view-start" class="view start-view" hidden=${!active}>
    <section class="start-card" aria-labelledby="start-title">
      <h1 id="start-title">md-wallpaper</h1>
      <p class="start-lede">View an image and preview how it fits each wallpaper layout.</p>
      <div class="start-actions">
        <${Button} id="start-file" variant="primary" onClick=${onOpenFile}>Select file…<//>
        <${Button} id="start-folder" onClick=${onOpenFolder}>Open folder…<//>
      </div>
      <div class="start-fallback">
        <${Button} id="start-choose" variant="ghost" onClick=${() => input.current.click()}>Choose folder…<//>
        <input ref=${input} id="input-folder" type="file" webkitdirectory hidden aria-label="Folder of images" onChange=${chooseFolder} />
        <p class="muted">If Open folder… refuses a folder such as Downloads or your home folder, use this instead. It lists the images read-only and does not remember the folder.</p>
      </div>
      <div id="drop-zone" class="drop-zone">
        <span>Drop an image or a folder here</span>
        <span class="muted">Works from your file manager, on this page or while browsing</span>
      </div>
      <div id="start-recent-wrap" class="start-recent" hidden=${recents.length === 0}>
        <h2>Recent folders</h2>
        <ul id="start-recent" class="start-recent-list">
          ${recents.map((r) => html`<li key=${r.id}>
            <${Button} class="recent-item" title=${`Open ${r.name}`} onClick=${() => onOpenRecent(r)}>${r.name}<//>
          </li>`)}
        </ul>
      </div>
      <p id="start-status" class="start-status" role="status">${status}</p>
    </section>
  </main>`;
}
