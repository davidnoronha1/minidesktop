import { Button, StartCard } from "@md/ui";
import { useRef } from "preact/hooks";

export function StartView({ active, recents, status, onOpenFile, onOpenFolder, onOpenRecent, onInputFolder }: any) {
  const input = useRef<HTMLInputElement>(null);
  const chooseFolder = (e: any) => {
    onInputFolder(e.currentTarget.files);
    e.currentTarget.value = "";
  };
  return (
    <main id="view-start" class="view" hidden={!active}>
      <StartCard
        title="md-wallpaper"
        titleId="start-title"
        subtitle="View an image and preview how it fits each wallpaper layout."
        actions={
          <>
            <Button id="start-file" variant="primary" onClick={onOpenFile}>
              Select file…
            </Button>
            <Button id="start-folder" onClick={onOpenFolder}>
              Open folder…
            </Button>
          </>
        }
        recents={
          recents.length > 0 && (
            <div id="start-recent-wrap">
              <ul id="start-recent" class="start-recent-list">
                {recents.map((r: any) => (
                  <li key={r.id}>
                    <Button class="recent-item" title={`Open ${r.name}`} onClick={() => onOpenRecent(r)}>
                      {r.name}
                    </Button>
                  </li>
                ))}
              </ul>
            </div>
          )
        }
        recentsTitle="Recent folders"
        error={
          <p id="start-status" class="start-status" role="status">
            {status}
          </p>
        }
      >
        <div class="start-fallback">
          <Button id="start-choose" variant="ghost" onClick={() => input.current?.click()}>
            Choose folder…
          </Button>
          <input
            ref={input}
            id="input-folder"
            type="file"
            {...({ webkitdirectory: true } as any)}
            hidden
            aria-label="Folder of images"
            onChange={chooseFolder}
          />
          <p class="muted">
            If Open folder… refuses a folder such as Downloads or your home folder, use this instead. It lists the
            images read-only and does not remember the folder.
          </p>
        </div>
        <div id="drop-zone" class="drop-zone">
          <span>Drop an image or a folder here</span>
          <span class="muted">Works from your file manager, on this page or while browsing</span>
        </div>
      </StartCard>
    </main>
  );
}
