import { StartCard } from "@aerogel/ui";
import { Button, Callout, Flex, Text } from "@radix-ui/themes";
import { ArrowLeft } from "lucide-preact";
import { useRef } from "preact/hooks";
import { browseFolder, leaveFolder, pickFile, pickFolder } from "./open";
import { type ListedFile, start } from "./state";
import styles from "./StartScreen.module.css";

function FileList({ id, files }: { id: string; files: ListedFile[] }) {
  return (
    <Flex id={id} direction="column" gap="1" maxHeight="180px" overflowY="auto">
      {files.map((file) => (
        <Button key={file.name} className={styles.file} variant="soft" color="gray" title={file.name} onClick={file.open}>
          <Text truncate>{file.name}</Text>
        </Button>
      ))}
    </Flex>
  );
}

function OpenButtons() {
  const input = useRef<HTMLInputElement>(null);
  const choose = (e: any) => {
    const files = [...e.currentTarget.files];
    e.currentTarget.value = "";
    browseFolder(files);
  };
  return (
    <>
      <Flex gap="2" wrap="wrap">
        <Button id="mdpdf-choose-btn" onClick={() => pickFile()}>
          Open file…
        </Button>
        <Button id="mdpdf-folder-btn" variant="soft" onClick={pickFolder}>
          Open folder…
        </Button>
        <Button id="mdpdf-browse-btn" variant="soft" color="gray" onClick={() => input.current?.click()}>
          Browse folder (read-only)
        </Button>
        <input
          ref={input}
          id="mdpdf-dir-input"
          type="file"
          {...({ webkitdirectory: true } as any)}
          hidden
          onChange={choose}
        />
      </Flex>
      <Text size="1" color="gray">
        or drop a PDF or a folder anywhere in this window
      </Text>
    </>
  );
}

function FolderPanel({ name, files }: { name: string; files: ListedFile[] }) {
  return (
    <Flex id="mdpdf-folder-panel" direction="column" gap="3">
      <Flex align="center" gap="3">
        <Button id="mdpdf-back-btn" variant="soft" color="gray" onClick={leaveFolder}>
          <ArrowLeft />
          Back
        </Button>
        <Text size="2" weight="medium" truncate>
          {name}
        </Text>
      </Flex>
      {files.length ? (
        <FileList id="mdpdf-folder-list" files={files} />
      ) : (
        <Text size="2" color="gray">
          No PDF files in this folder.
        </Text>
      )}
    </Flex>
  );
}

export function StartScreen() {
  if (!start.value) return null;
  const { error, recent, folder } = start.value;
  return (
    <Flex id="mdpdf-open-screen" className={styles.screen} align="center" justify="center">
      <StartCard
        title="md-pdf"
        subtitle="PDF viewer & annotator. Saves straight back to the file."
        icon={<img src="/icon.svg" alt="" width="36" height="36" />}
        recents={!folder && recent.length > 0 && <FileList id="mdpdf-recent-list" files={recent} />}
        error={
          error && (
            <Callout.Root id="mdpdf-open-error" color="red" size="1">
              <Callout.Text>{error}</Callout.Text>
            </Callout.Root>
          )
        }
      >
        {folder ? <FolderPanel {...folder} /> : <OpenButtons />}
      </StartCard>
    </Flex>
  );
}
