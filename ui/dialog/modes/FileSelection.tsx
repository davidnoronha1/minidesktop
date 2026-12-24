// The file chooser: opens files or a folder, or picks a name to save under.

import { neutralButton } from "../../controlStyles";
import { Button, Callout, Checkbox, Flex, IconButton, Text, TextField } from "@radix-ui/themes";
import { ArrowUp, File, Folder, House, Search } from "lucide-preact";
import { useEffect, useRef, useState } from "preact/hooks";
import { accept } from "../../../dialog/src/app";
import { type Entry, formatSize, homeFolder, list, makeFolder, resolve, startAt, stat } from "../../../dialog/src/files";
import { CancelButton, focus, Frame } from "../Frame";
import styles from "./FileSelection.module.css";

const onEnter = (fn: () => void) => (e: any) => {
  if (e.key !== "Enter") return;
  e.preventDefault();
  fn();
};

function PathBar({ path, onOpen, onHome }: any) {
  const [text, setText] = useState(path);
  useEffect(() => setText(path), [path]);
  const go = () => onOpen(text.trim());
  return (
    <Flex gap="2">
      <IconButton type="button" {...neutralButton} title="Up" onClick={() => onOpen("..")}>
        <ArrowUp />
      </IconButton>
      <IconButton type="button" {...neutralButton} title="Home" onClick={onHome}>
        <House />
      </IconButton>
      <Flex flexGrow="1" direction="column">
        <TextField.Root placeholder="Path" value={text} onChange={(e) => setText(e.currentTarget.value)} onKeyDown={onEnter(go)} />
      </Flex>
      <Button type="button" {...neutralButton} onClick={go}>
        Go
      </Button>
    </Flex>
  );
}

function FileRow({ entry, selected, ...events }: any) {
  const isFolder = entry.kind === "directory";
  return (
    <Flex
      className={`md-selectable ${styles.row}`}
      align="center"
      gap="2"
      px="3"
      py="1"
      aria-selected={selected}
      data-testid="file"
      {...events}
    >
      {isFolder ? <Folder /> : <File />}
      <Text size="2" truncate style={{ flex: 1 }} data-testid="file-name">
        {entry.name}
      </Text>
      <Text size="1" color="gray">
        {!isFolder && formatSize(entry.size)}
      </Text>
    </Flex>
  );
}

function NewFolder({ onCreate, onCancel }: any) {
  const [name, setName] = useState("");
  const create = () => name.trim() && onCreate(name.trim());
  const cancelOnEscape = (e: any) => {
    if (e.key !== "Escape") return;
    e.preventDefault();
    onCancel();
  };
  return (
    <Flex gap="2" onKeyDown={cancelOnEscape}>
      <Flex flexGrow="1" direction="column">
        <TextField.Root
          ref={focus}
          placeholder="New folder name"
          value={name}
          onChange={(e) => setName(e.currentTarget.value)}
          onKeyDown={onEnter(create)}
        />
      </Flex>
      <Button type="button" onClick={create}>
        Create
      </Button>
      <Button type="button" {...neutralButton} onClick={onCancel}>
        Cancel
      </Button>
    </Flex>
  );
}

function Overwrite({ path, name }: { path: string; name: string }) {
  return (
    <Callout.Root size="1" color="amber" data-testid="confirm">
      <Flex align="center" justify="between" gap="3">
        <Callout.Text>"{name}" already exists. Overwrite?</Callout.Text>
        <Button type="button" size="1" color="amber" onClick={() => accept([path])}>
          Overwrite
        </Button>
      </Flex>
    </Callout.Root>
  );
}

export function FileSelection({ spec }: any) {
  const [folder, setFolder] = useState({ path: "", entries: [] as Entry[] });
  const [selected, setSelected] = useState<ReadonlySet<string>>(new Set());
  const [filter, setFilter] = useState("");
  const [showHidden, setShowHidden] = useState(false);
  const [saveName, setSaveName] = useState("");
  const [prompt, setPrompt] = useState<"folder" | { path: string; name: string } | null>(null);
  const [error, setError] = useState("");
  const anchor = useRef(-1);
  const home = useRef("/");

  const query = filter.trim().toLowerCase();
  const visible = folder.entries.filter(
    ({ name }) => (showHidden || !name.startsWith(".")) && name.toLowerCase().includes(query),
  );
  const pathOf = (entry: Entry) => resolve(folder.path, entry.name);
  const canAccept = spec.save ? saveName.trim() !== "" : spec.directory || selected.size > 0;

  async function attempt(fn: () => Promise<void>) {
    setError("");
    try {
      await fn();
    } catch (e: any) {
      setError(e.message);
    }
  }

  const navigate = (target: string) =>
    attempt(async () => {
      setPrompt(null);
      const path = resolve(folder.path || home.current, target);
      setFolder({ path, entries: await list(path) });
      setSelected(new Set());
      anchor.current = -1;
    });

  useEffect(() => {
    attempt(async () => {
      home.current = await homeFolder();
    }).then(async () => {
      const start = spec.filename ? await startAt(spec.filename).catch(() => null) : null;
      if (spec.save && start) setSaveName(start.name);
      navigate(start?.folder || home.current);
    });
  }, []);

  const save = (name: string) =>
    attempt(async () => {
      if (!name) return;
      const path = resolve(folder.path, name);
      const asked = typeof prompt === "object" && prompt?.path === path;
      if (spec.confirm_overwrite && !asked && (await stat(path)).exists) setPrompt({ path, name });
      else accept([path]);
    });

  function done() {
    if (spec.save) return save(saveName.trim());
    const picked = selected.size || !spec.directory ? [...selected] : [folder.path];
    accept(spec.multiple ? picked : picked.slice(0, 1));
  }

  function click(e: any, entry: Entry, index: number) {
    const many = spec.multiple && !spec.save;
    let next = new Set([pathOf(entry)]);
    if (e.shiftKey && anchor.current >= 0 && many) {
      const [from, to] = [anchor.current, index].sort((a, b) => a - b);
      next = new Set(visible.slice(from, to + 1).map(pathOf));
    } else if ((e.ctrlKey || e.metaKey) && many) {
      next = new Set(selected).add(pathOf(entry));
      if (selected.has(pathOf(entry))) next.delete(pathOf(entry));
    }
    anchor.current = index;
    setPrompt(null);
    setSelected(next);
    if (spec.save && entry.kind !== "directory") setSaveName(entry.name);
  }

  function open(entry: Entry) {
    if (entry.kind === "directory") navigate(entry.name);
    else if (!spec.directory) spec.save ? save(entry.name) : accept([pathOf(entry)]);
  }

  return (
    <Frame
      buttons={
        <>
          <CancelButton />
          <Button type="button" disabled={!canAccept} onClick={done}>
            {spec.save ? "Save" : "Open"}
          </Button>
        </>
      }
    >
      <PathBar path={folder.path} onOpen={navigate} onHome={() => navigate(home.current)} />
      <Flex gap="3" align="center">
        <Flex flexGrow="1" direction="column">
          <TextField.Root placeholder="Filter..." value={filter} onChange={(e) => setFilter(e.currentTarget.value)}>
            <TextField.Slot>
              <Search />
            </TextField.Slot>
          </TextField.Root>
        </Flex>
        <Text as="label" size="2">
          <Flex align="center" gap="2">
            <Checkbox checked={showHidden} onCheckedChange={(on) => setShowHidden(on === true)} />
            Show hidden
          </Flex>
        </Text>
        {spec.save && (
          <Button type="button" {...neutralButton} onClick={() => setPrompt("folder")}>
            New folder
          </Button>
        )}
      </Flex>
      <div class={styles.list} data-testid="files">
        {visible.map((entry, i) => (
          <FileRow
            key={entry.name}
            entry={entry}
            selected={selected.has(pathOf(entry))}
            onClick={(e: any) => click(e, entry, i)}
            onDblClick={() => open(entry)}
          />
        ))}
      </div>
      {spec.save && (
        <TextField.Root
          placeholder="File name"
          value={saveName}
          onChange={(e) => {
            setSaveName(e.currentTarget.value);
            setPrompt(null);
          }}
          onKeyDown={onEnter(done)}
        >
          <TextField.Slot>Name:</TextField.Slot>
        </TextField.Root>
      )}
      {prompt === "folder" ? (
        <NewFolder
          onCreate={(name: string) =>
            attempt(async () => {
              await makeFolder(resolve(folder.path, `./${name}`));
              await navigate(".");
            })
          }
          onCancel={() => setPrompt(null)}
        />
      ) : (
        prompt && <Overwrite {...prompt} />
      )}
      {error && (
        <Text size="1" color="red">
          {error}
        </Text>
      )}
    </Frame>
  );
}
