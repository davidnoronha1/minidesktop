import { StartCard } from "@aerogel/ui";
import { Box, Button, Callout, Flex, Text } from "@radix-ui/themes";
import { useRef } from "preact/hooks";
import { openInputFolder, openRecent, pickFile, pickFolder } from "../open";
import { message, recents } from "../state";
import { View } from "./View";

const OpenButtons = () => (
  <>
    <Button id="start-file" onClick={pickFile}>
      Select file…
    </Button>
    <Button id="start-folder" variant="soft" onClick={pickFolder}>
      Open folder…
    </Button>
  </>
);

function ChooseFolder() {
  const input = useRef<HTMLInputElement>(null);
  const choose = (e: any) => {
    const files = [...e.currentTarget.files];
    e.currentTarget.value = "";
    openInputFolder(files);
  };
  return (
    <Flex direction="column" align="start" gap="2">
      <Button id="start-choose" variant="soft" color="gray" onClick={() => input.current?.click()}>
        Choose folder…
      </Button>
      <input
        ref={input}
        id="input-folder"
        type="file"
        {...({ webkitdirectory: true } as any)}
        hidden
        aria-label="Folder of images"
        onChange={choose}
      />
      <Text size="1" color="gray">
        If Open folder… refuses a folder such as Downloads or your home folder, use this instead. It lists the images
        read-only and does not remember the folder.
      </Text>
    </Flex>
  );
}

const RecentFolders = () => (
  <Flex id="start-recent" direction="column" align="start" gap="2">
    {recents.value.map((recent) => (
      <Button
        key={recent.id}
        data-testid="recent"
        variant="soft"
        color="gray"
        title={`Open ${recent.name}`}
        onClick={() => openRecent(recent)}
      >
        {recent.name}
      </Button>
    ))}
  </Flex>
);

export const StartView = () => (
  <View name="start">
    <Box m="auto" p="5">
      <StartCard
        title="md-wallpaper"
        titleId="start-title"
        subtitle="View an image and preview how it looks as a wallpaper."
        actions={<OpenButtons />}
        recentsTitle="Recent folders"
        recents={recents.value.length > 0 && <RecentFolders />}
        error={
          message.value && (
            <Callout.Root id="start-status" size="1" color="amber" role="status">
              <Callout.Text>{message.value}</Callout.Text>
            </Callout.Root>
          )
        }
      >
        <ChooseFolder />
        <Text size="1" color="gray">
          or drop an image or a folder anywhere in this window
        </Text>
      </StartCard>
    </Box>
  </View>
);
