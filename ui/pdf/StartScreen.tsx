import { neutralButton } from "../controlStyles";
import { StartCard } from "@aerogel/ui";
import { Backdrop } from "../Backdrop";
import threads from "../backdrops/threads.webp?inline";
import { Button, Flex, Text } from "@radix-ui/themes";
import { ArrowLeft } from "lucide-preact";
import { DropHelp, FileList, FolderPicker, OpenFileActions } from "../FileControls";
import { Notice } from "../Notice";
import { browseFolder, leaveFolder, pickFile, pickFolder } from "../../pdf/src/open";
import { type ListedFile, start } from "../../pdf/src/state";
import styles from "./StartScreen.module.css";

function FolderPanel({ name, files }: { name: string; files: ListedFile[] }) {
  return (
    <Flex id="mdpdf-folder-panel" direction="column" gap="3">
      <Flex align="center" gap="3">
        <Button id="mdpdf-back-btn" {...neutralButton} onClick={leaveFolder}>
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
      <Backdrop image={threads} opacity={0.7} />
      <StartCard
        title="md-pdf"
        subtitle="PDF viewer & annotator. Saves straight back to the file."
        icon={<img src="/icon.svg" alt="" width="36" height="36" />}
        actions={!folder && (
          <>
            <OpenFileActions fileId="mdpdf-choose-btn" folderId="mdpdf-folder-btn" onFile={pickFile} onFolder={pickFolder} />
            <FolderPicker buttonId="mdpdf-browse-btn" inputId="mdpdf-dir-input" inputLabel="Folder of PDFs" onPick={browseFolder} />
          </>
        )}
        recents={!folder && recent.length > 0 && <FileList id="mdpdf-recent-list" files={recent} />}
        error={error && <Notice id="mdpdf-open-error" color="red">{error}</Notice>}
      >
        {folder ? <FolderPanel {...folder} /> : <DropHelp fileType="a PDF" />}
      </StartCard>
    </Flex>
  );
}
