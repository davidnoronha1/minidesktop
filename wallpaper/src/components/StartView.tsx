import { Button, StartCard } from "@aerogel/ui";
import { useRef } from "preact/hooks";
import { View } from "./View";
import styles from "./StartView.module.css";

export function StartView({ active, recents, status, onOpenFile, onOpenFolder, onOpenRecent, onInputFolder }: any) {
  const input = useRef<HTMLInputElement>(null);
  const chooseFolder = (e: any) => {
    onInputFolder(e.currentTarget.files);
    e.currentTarget.value = "";
  };
  return (
    <View id="view-start" class={styles.start} active={active}>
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
              <ul id="start-recent" class={styles.recents}>
                {recents.map((r: any) => (
                  <li key={r.id}>
                    <Button data-testid="recent" title={`Open ${r.name}`} onClick={() => onOpenRecent(r)}>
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
          <p id="start-status" class={styles.status} role="status">
            {status}
          </p>
        }
      >
        <div class={styles.fallback}>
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
          <p class={styles.muted}>
            If Open folder… refuses a folder such as Downloads or your home folder, use this instead. It lists the
            images read-only and does not remember the folder.
          </p>
        </div>
        <div id="drop-zone" class={styles.dropZone}>
          <span>Drop an image or a folder here</span>
          <span class={styles.muted}>Works from your file manager, on this page or while browsing</span>
        </div>
      </StartCard>
    </View>
  );
}
