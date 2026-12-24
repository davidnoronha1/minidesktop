import { neutralButton } from "../../controlStyles";
import { ArrowLeft } from "lucide-preact";
import { OpenFileActions } from "../../FileControls";
import { ToolButton, ViewerControls } from "../../ViewerControls";
import { TitleBar } from "@aerogel/ui";
import { Button, Checkbox, DropdownMenu, Flex, Text } from "@radix-ui/themes";
import { openRecent, pickFile, pickFolder } from "../../../image-viewer/src/open";
import { index, item, items, recents, recursive, show, source, step, toolsOpen, view } from "../../../image-viewer/src/state";

const Subfolders = () => (
  <Text as="label" id="recursive-wrap" size="2" title="Include images in subfolders">
    <Flex align="center" gap="2">
      <Checkbox
        id="chk-recursive"
        checked={recursive.value}
        onCheckedChange={(on) => {
          recursive.value = on === true;
        }}
      />
      Subfolders
    </Flex>
  </Text>
);

const RecentFolders = () => (
  <DropdownMenu.Root>
    <DropdownMenu.Trigger>
      <Button id="recent-menu" size="1" {...neutralButton}>
        Recent
        <DropdownMenu.TriggerIcon />
      </Button>
    </DropdownMenu.Trigger>
    <DropdownMenu.Content>
      {recents.value.map((recent) => (
        <DropdownMenu.Item key={recent.id} onSelect={() => openRecent(recent)}>
          {recent.name}
        </DropdownMenu.Item>
      ))}
    </DropdownMenu.Content>
  </DropdownMenu.Root>
);

function LibraryControls() {
  const locked = source.value?.locked;
  return (
    <>
      {source.value?.isFolder && <Subfolders />}
      {recents.value.length > 0 && <RecentFolders />}
      {locked && (
        <Button id="btn-reopen" size="1" onClick={() => openRecent(locked)}>
          Reopen {locked.name}
        </Button>
      )}
      <OpenFileActions fileId="btn-file" folderId="btn-open" onFile={pickFile} onFolder={pickFolder}
        size="1" primary="folder" />
    </>
  );
}

function titles() {
  const count = items.value.length;
  if (view.value === "wallpaper") return ["Wallpaper layouts", item.value?.name];
  if (view.value === "viewer") return [item.value?.name];
  if (view.value === "grid") return [source.value?.name, `${count} image${count === 1 ? "" : "s"}`];
  return ["md-image-viewer"];
}

export function AppHeader() {
  const [title, subtitle] = titles();
  return (
    <TitleBar
      start={view.value === "viewer" && (
        <ToolButton id="btn-to-grid" icon={ArrowLeft} label="Library"
          title="Library (Esc)" onClick={() => show("grid")} />
      )}
      title={title ?? ""} titleId="header-title" subtitle={subtitle} subtitleId="header-sub">
      {view.value === "grid" && <LibraryControls />}
      {view.value === "viewer" && (
        <ViewerControls current={index.value + 1} count={items.value.length} step={step}
          expanded={toolsOpen.value} toggle={() => (toolsOpen.value = !toolsOpen.value)} />
      )}
    </TitleBar>
  );
}
