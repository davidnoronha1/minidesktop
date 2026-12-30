import { StartCard } from "@aerogel/ui";
import { Backdrop, behind } from "../../Backdrop";
import silk from "../../backdrops/silk.webp?inline";
import { Box, Flex, Text } from "@radix-ui/themes";
import { DropHelp, FileList, FolderPicker, OpenFileActions } from "../../FileControls";
import { Notice } from "../../Notice";
import { openInputFolder, openRecent, pickFile, pickFolder } from "../../../image-viewer/src/open";
import { message, recents } from "../../../image-viewer/src/state";
import { View } from "./View";

export const StartView = () => (
  <View name="start">
    <Flex className={behind} flexGrow="1" flexShrink="0">
      <Backdrop image={silk} opacity={0.6} />
      <Box m="auto" p="5">
        <StartCard
          title="md-image-viewer"
          titleId="start-title"
          subtitle="View an image and preview how it looks as a wallpaper."
          actions={
            <OpenFileActions fileId="start-file" folderId="start-folder" onFile={pickFile} onFolder={pickFolder} />
          }
          recentsTitle="Recent folders"
          recents={recents.value.length > 0 && (
            <FileList id="start-recent" itemTestId="recent" files={recents.value.map((recent) => ({
              id: recent.id,
              name: recent.name,
              open: () => openRecent(recent),
            }))} />
          )}
          error={
            message.value && <Notice id="start-status" color="amber" role="status">{message.value}</Notice>
          }
        >
          <Flex direction="column" align="start" gap="2">
            <FolderPicker buttonId="start-choose" inputId="input-folder" inputLabel="Folder of images" onPick={openInputFolder} />
            <Text size="1" color="gray">
              Use this if Open folder… refuses a folder such as Downloads or your home folder.
              The folder won't be remembered.
            </Text>
          </Flex>
          <DropHelp fileType="an image" />
        </StartCard>
      </Box>
    </Flex>
  </View>
);
