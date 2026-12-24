import { neutralButton } from "./controlStyles";
import { Button, Flex, Text } from "@radix-ui/themes";
import { useRef } from "preact/hooks";

interface OpenFileActionsProps {
  fileId: string;
  folderId: string;
  onFile: () => void;
  onFolder: () => void;
  size?: "1" | "2";
  primary?: "file" | "folder";
}

export function OpenFileActions({ fileId, folderId, onFile, onFolder, size, primary = "file" }: OpenFileActionsProps) {
  return (
    <>
      <Button id={fileId} size={size} variant={primary === "file" ? "solid" : "soft"} onClick={onFile}>
        Open file…
      </Button>
      <Button id={folderId} size={size} variant={primary === "folder" ? "solid" : "soft"} onClick={onFolder}>
        Open folder…
      </Button>
    </>
  );
}

interface FolderPickerProps {
  buttonId: string;
  inputId: string;
  inputLabel: string;
  onPick: (files: File[]) => void;
}

export function FolderPicker({ buttonId, inputId, inputLabel, onPick }: FolderPickerProps) {
  const input = useRef<HTMLInputElement>(null);
  return (
    <>
      <Button id={buttonId} {...neutralButton} onClick={() => input.current?.click()}>
        Browse folder (read-only)
      </Button>
      <input
        ref={input}
        id={inputId}
        type="file"
        {...{ webkitdirectory: true }}
        hidden
        aria-label={inputLabel}
        onChange={(event) => {
          const files = Array.from(event.currentTarget.files ?? []);
          event.currentTarget.value = "";
          onPick(files);
        }}
      />
    </>
  );
}

interface FileListItem {
  id?: string | number;
  name: string;
  open: () => void;
}

export function DropHelp({ fileType }: { fileType: "a PDF" | "an image" }) {
  return <Text size="1" color="gray">or drop {fileType} or a folder anywhere in this window</Text>;
}

export function FileList({ id, files, itemTestId }: { id: string; files: FileListItem[]; itemTestId?: string }) {
  return (
    <Flex id={id} direction="column" gap="1" maxHeight="180px" overflowY="auto">
      {files.map(({ id, name, open }) => (
        <Button key={id ?? name} className="md-list-button" {...neutralButton}
          title={name} data-testid={itemTestId} onClick={open}>
          <Text truncate>{name}</Text>
        </Button>
      ))}
    </Flex>
  );
}
