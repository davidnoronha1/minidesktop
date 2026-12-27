import { TitleBar } from "@aerogel/ui";
import { Button, Card, Flex, Heading, Select, Text, TextField } from "@radix-ui/themes";
import { ArrowLeft, FolderOpen, Search, Type } from "lucide-preact";
import { useEffect, useMemo, useRef, useState } from "preact/hooks";
import {
  groupFamilies,
  installedFonts,
  launchedFonts,
  pickedFonts,
  queryLocalFonts,
  WEIGHT_STOPS,
  weightLabel,
  type Family,
  type FontEntry,
} from "../../font/src/fonts";
import { DesktopTheme } from "../DesktopTheme";
import { FileDropTarget } from "../FileDropTarget";
import { Notice } from "../Notice";
import { ControlBar, ToolButton } from "../ViewerControls";
import { neutralButton } from "../controlStyles";
import { FamilyCard, FamilyView, passage, Range } from "./Specimen";
import styles from "./App.module.css";

const defaultSample = "The quick brown fox jumps over the lazy dog.";
type Access = "idle" | "loading" | "ready" | "blocked";

function Gallery({ fonts, search, text, weight, synthWeight, onOpen }: {
  fonts: FontEntry[];
  search: string;
  text: string;
  weight: number | null;
  synthWeight: boolean;
  onOpen: (group: Family) => void;
}) {
  const groups = useMemo(() => groupFamilies(fonts), [fonts]);
  const matches = groups.filter((group) => group.faces.some((font) =>
    `${font.name} ${font.style} ${font.source}`.toLowerCase().includes(search)));
  return (
    <>
      <Text size="2" color="gray" role="status">
        {matches.length === 1 ? "1 family" : `${matches.length} families`}
      </Text>
      {matches.length ? (
        <div className={styles.grid}>
          {matches.map((group) => (
            <FamilyCard
              key={group.faces[0].id}
              group={group}
              text={text}
              weight={weight}
              synthWeight={synthWeight}
              onOpen={() => onOpen(group)}
            />
          ))}
        </div>
      ) : <Text size="2" color="gray">No fonts match your search.</Text>}
    </>
  );
}

export function App() {
  const [sample, setSample] = useState("");
  const [longText, setLongText] = useState(passage);
  const [size, setSize] = useState(32);
  const [weight, setWeight] = useState<number | null>(null);
  const [synthWeight, setSynthWeight] = useState(false);
  const [search, setSearch] = useState("");
  const [access, setAccess] = useState<Access>("idle");
  const [installed, setInstalled] = useState<FontEntry[]>([]);
  const [opened, setOpened] = useState<FontEntry[]>([]);
  const [selected, setSelected] = useState<Family | null>(null);
  const picker = useRef<HTMLInputElement>(null);
  const scroller = useRef<HTMLElement>(null);
  const requesting = useRef(false);

  async function browseFonts(automatic = false) {
    if (!queryLocalFonts || requesting.current) return;
    requesting.current = true;
    setAccess("loading");
    try {
      const fonts = await installedFonts();
      setInstalled(fonts);
      setAccess(fonts.length ? "ready" : automatic ? "idle" : "blocked");
    } catch {
      setAccess(automatic ? "idle" : "blocked");
    } finally {
      requesting.current = false;
    }
  }

  useEffect(() => {
    if (!queryLocalFonts) return;
    let active = true;
    void navigator.permissions.query({ name: "local-fonts" as PermissionName }).then(({ state }) => {
      if (active && state === "granted") void browseFonts(true);
    }).catch(() => {});
    return () => { active = false; };
  }, []);

  useEffect(() => {
    void launchedFonts().then((fonts) => {
      if (fonts.length) setOpened((previous) => [...previous, ...fonts]);
    });
  }, []);

  useEffect(() => {
    if (!selected) return;
    function back(event: KeyboardEvent) {
      if (event.key === "Escape" && !event.defaultPrevented) setSelected(null);
    }
    window.addEventListener("keydown", back);
    return () => window.removeEventListener("keydown", back);
  }, [selected]);

  async function openFiles(files: Iterable<File>) {
    const fonts = await pickedFonts(files);
    if (!fonts.length) return;
    setSelected(null);
    setOpened((previous) => [...fonts, ...previous]);
    setSearch("");
    scroller.current?.scrollTo(0, 0);
  }

  const searchTerms = search.trim().toLowerCase();
  const gallery = {
    search: searchTerms,
    text: sample || defaultSample,
    weight,
    synthWeight,
    onOpen: setSelected,
  };

  return (
    <DesktopTheme layout="column" nativeControls>
      <TitleBar title={selected?.name ?? "Font Viewer"} start={selected ? (
        <ToolButton icon={ArrowLeft} label="Back to fonts" onClick={() => setSelected(null)} />
      ) : <Type aria-hidden="true" />}>
        <Button size="1" {...neutralButton} onClick={() => picker.current?.click()}>
          <FolderOpen /> Open files…
        </Button>
        <input ref={picker} type="file" accept=".ttf,.otf,.woff,.woff2" multiple hidden onChange={(event) => {
          const input = event.currentTarget;
          if (input.files) openFiles(input.files);
          input.value = "";
        }} />
      </TitleBar>

      <ControlBar hidden={!!selected}>
        <div className={styles.controls}>
          <TextField.Root size="2" aria-label="Search fonts" placeholder="Search fonts"
            value={search} onInput={(event) => setSearch(event.currentTarget.value)}>
            <TextField.Slot><Search size={15} /></TextField.Slot>
          </TextField.Root>
          <TextField.Root size="2" aria-label="Preview text" placeholder="Type your own preview"
            value={sample} onInput={(event) => {
              setSample(event.currentTarget.value);
              setLongText(event.currentTarget.value || passage);
            }}>
            <TextField.Slot><Type size={15} /></TextField.Slot>
          </TextField.Root>
          <Range label="Size" min={12} max={96} value={size} unit=" px" onChange={setSize} />
          <Select.Root
            size="2"
            value={weight === null ? "auto" : String(weight)}
            onValueChange={(value) => setWeight(value === "auto" ? null : Number(value))}
          >
            <Select.Trigger aria-label="Weight" placeholder="Weight" />
            <Select.Content>
              <Select.Item value="auto">Auto weight</Select.Item>
              {WEIGHT_STOPS.map((stop) => (
                <Select.Item key={stop} value={String(stop)}>{stop} {weightLabel(stop)}</Select.Item>
              ))}
            </Select.Content>
          </Select.Root>
          <Button
            size="2"
            variant={synthWeight ? "solid" : neutralButton.variant}
            color={synthWeight ? undefined : neutralButton.color}
            aria-pressed={synthWeight}
            title="Allow browser artificial (faux) bold synthesis"
            onClick={() => setSynthWeight((on) => !on)}
          >
            Artificial
          </Button>
        </div>
      </ControlBar>

      {selected && (
        <FamilyView
          key={selected.faces[0].id}
          group={selected}
          text={longText}
          setText={setLongText}
          initialWeight={weight}
          initialSynthWeight={synthWeight}
        />
      )}
      <main hidden={!!selected} ref={scroller} className={styles.browser} style={{ "--specimen-size": `${size}px` }}>
        <div className={styles.content}>
          {opened.length > 0 && (
            <section className={styles.section} aria-labelledby="opened-fonts">
              <Heading as="h2" size="5" id="opened-fonts">Opened files</Heading>
              <Gallery fonts={opened} {...gallery} />
            </section>
          )}

          <section className={styles.section} aria-labelledby="installed-fonts">
            <Heading as="h2" size="5" id="installed-fonts">Installed fonts</Heading>
            {access === "ready" ? (
              <Gallery fonts={installed} {...gallery} />
            ) : (
              <Card className={styles.access}>
                <Flex align="center" gap="3" justify="between" wrap="wrap">
                  <Notice role="status">
                    {!queryLocalFonts ? "This browser cannot list installed fonts." :
                      access === "blocked" ? "Could not access installed fonts. Check the app’s browser permissions or open a font file." :
                      access === "loading" ? "Loading installed fonts…" :
                      "Allow access to preview the fonts installed on your system."}
                  </Notice>
                  {queryLocalFonts && (
                    <Button size="2" disabled={access === "loading"} onClick={() => void browseFonts()}>
                      Browse installed fonts
                    </Button>
                  )}
                </Flex>
              </Card>
            )}
          </section>
        </div>
      </main>
      <FileDropTarget label="Drop font files to open" onDrop={(data) => openFiles(data.files)} />
    </DesktopTheme>
  );
}
