import { TitleBar } from "@aerogel/ui";
import { Button, Code, Flex, SegmentedControl, Select, Slider, Text, TextArea, TextField } from "@radix-ui/themes";
import { Copy, Dices, Flower2, Grid3x3, Image, Power, Save, Sparkles, Undo2, Wallpaper } from "lucide-preact";
import type { ComponentChildren } from "preact";
import { useEffect, useRef, useState } from "preact/hooks";
import * as desktop from "../../wallpaper/window/src/desktop";
import imageShader from "../../wallpaper/window/src/image.frag" with { type: "text" };
import starter from "../../wallpaper/window/src/starter.frag" with { type: "text" };
import { command, defaults, flowers, fromPpm, kindOf, newSeed, toPpm, unpack, type Options, type Wall } from "../../wallpaper/window/src/wall";
import life from "../../wallpaper/shaders/life.frag" with { type: "text" };
import { DesktopTheme } from "../DesktopTheme";
import { FileDropTarget } from "../FileDropTarget";
import { Notice } from "../Notice";
import { ControlBar } from "../ViewerControls";
import { neutralButton } from "../controlStyles";
import styles from "./App.module.css";

/** After the last change, so that typing or dragging a slider doesn't start a wallpaper for every step. */
const PAUSE = 400;

function Row({ label, children }: { label: string; children: ComponentChildren }) {
  return (
    <Flex align="center" gap="3">
      <Text size="2" color="gray" style={{ width: 130, flex: "none" }}>{label}</Text>
      {children}
    </Flex>
  );
}

function Range({ label, value, min, max, unit, onChange }: {
  label: string; value: number; min: number; max: number; unit: string; onChange: (value: number) => void;
}) {
  return (
    <Row label={label}>
      <Slider aria-label={label} value={[value]} min={min} max={max} onValueChange={([to]) => onChange(to)} style={{ maxWidth: 280 }} />
      <Text size="2" wrap="nowrap">{value} {unit}</Text>
    </Row>
  );
}

function Picture({ ppm }: { ppm: Uint8Array }) {
  const canvas = useRef<HTMLCanvasElement>(null);
  useEffect(() => {
    const image = fromPpm(ppm);
    Object.assign(canvas.current!, { width: image.width, height: image.height });
    canvas.current!.getContext("2d")!.putImageData(image, 0, 0);
  }, [ppm]);
  return <canvas ref={canvas} className={styles.image} />;
}

function Entry({ icon: Icon, name, chosen, onClick }: { icon: typeof Image; name: string; chosen: boolean; onClick: () => void }) {
  return (
    <Button className="md-list-button md-selectable" role="option" aria-selected={chosen} {...neutralButton}
      variant="ghost" m="0" title={name} onClick={onClick}>
      <Icon /> <Text truncate>{name}</Text>
    </Button>
  );
}

export function App() {
  const [wall, setWall] = useState<Wall>({ options: defaults });
  /** The saved file it came from. */
  const [file, setFile] = useState<string | null>(null);
  /** Changed since it was saved or chosen. */
  const [edited, setEdited] = useState(false);
  const [name, setName] = useState("");
  const [saved, setSaved] = useState<desktop.SavedWall[]>([]);
  const [status, setStatus] = useState<desktop.Status>("none");
  const [live, setLive] = useState(false);
  const [notice, setNotice] = useState<{ text: string; error?: boolean } | null>(null);
  /** What the desktop had when this window opened. */
  const [before, setBefore] = useState<{ wall: Wall | null; status: desktop.Status } | null>(null);
  const [touched, setTouched] = useState(false);
  const picker = useRef<HTMLInputElement>(null);
  const timer = useRef<ReturnType<typeof setTimeout>>(undefined);
  const queue = useRef<Promise<void>>(Promise.resolve());
  const newest = useRef(0);
  /** `wall` isn't on the desktop: too new, or its shader is wrong. */
  const unshown = useRef(false);

  async function attempt(step: () => Promise<void>) {
    try {
      await step();
    } catch (err) {
      setNotice({ text: (err as Error).message || String(err), error: true });
    }
  }

  useEffect(() => {
    void attempt(async () => {
      const [last, running, files] = await Promise.all([desktop.last(), desktop.status(), desktop.list()]);
      if (last) setWall(last);
      setBefore({ wall: last, status: running });
      setStatus(running);
      setLive(running === "live");
      setSaved(files);
    });
    return () => clearTimeout(timer.current);
  }, []);

  /** One at a time, and of those that wait only the newest. */
  function apply(step: () => Promise<unknown>, next: desktop.Status) {
    clearTimeout(timer.current);
    const turn = ++newest.current;
    setTouched(true);
    queue.current = queue.current.then(async () => {
      if (turn !== newest.current) return;
      try {
        await step();
        setStatus(next);
        if (turn === newest.current) setNotice(null);
      } catch (err) {
        if (turn === newest.current) setNotice({ text: (err as Error).message, error: true });
      }
    });
  }

  async function put(next: Wall, moving: boolean) {
    await desktop.show(next, moving);
    unshown.current = false;
  }

  function show(next: Wall, pause = 0) {
    setWall(next);
    clearTimeout(timer.current);
    unshown.current = true;
    timer.current = setTimeout(() => apply(() => put(next, live), live ? "live" : "still"), pause);
  }

  function choose(next: Wall, from: desktop.SavedWall | null = null) {
    setFile(from?.path ?? null);
    setName(from?.name ?? "");
    setEdited(false);
    show(next);
  }

  function edit(change: Partial<Wall>) {
    setEdited(true);
    show({ ...wall, ...change }, PAUSE);
  }
  const set = (change: Partial<Options>) => edit({ options: { ...wall.options, ...change } });

  function setMode(next: boolean) {
    setLive(next);
    // Without a change to show, still keeps the picture that is on the screen.
    apply(() => (unshown.current ? put(wall, next) : desktop.showLast(next)), next ? "live" : "still");
  }

  function putBack() {
    const { wall: old, status: was } = before!;
    setFile(null);
    setName("");
    setEdited(false);
    setWall(old ?? { options: defaults });
    setLive(was === "live");
    unshown.current = false;
    apply(async () => {
      // Also when it wasn't shown: it is the one for next time.
      if (old) await desktop.show(old, was === "live");
      if (was === "none") await desktop.stop();
    }, was);
    setTouched(false);
  }

  const open = (picked: File) => attempt(async () => {
    if (picked.name.endsWith(".wall")) return choose(await unpack(picked));
    const image = await toPpm(picked).catch(() => { throw new Error(`${picked.name} isn't an image that can be shown.`); });
    // Into a shader that draws one. Otherwise a wallpaper of its own.
    if (wall.shader !== undefined && /\bsampler2D\s+image\b/.test(wall.shader)) edit({ image });
    else choose({ options: defaults, image });
  });

  const save = () => attempt(async () => {
    const path = await desktop.save(wall, name.trim(), file);
    setFile(path);
    setEdited(false);
    setSaved(await desktop.list());
    setNotice({ text: `Saved ${path}` });
  });

  const copy = (text: string) => attempt(async () => {
    await navigator.clipboard.writeText(text);
    setNotice({ text: "Copied" });
  });

  const kind = kindOf(wall);
  const { options } = wall;
  const line = command(wall, edited ? null : file, live);
  const isNew = !file;

  return (
    <DesktopTheme layout="column" nativeControls>
      <TitleBar title="Wallpaper" start={<Wallpaper aria-hidden="true" />} />
      <ControlBar>
        <SegmentedControl.Root size="2" value={live ? "live" : "still"} onValueChange={(to) => setMode(to === "live")}>
          <SegmentedControl.Item value="still" title="Drawn once, in a few MB of memory">Still</SegmentedControl.Item>
          <SegmentedControl.Item value="live" title="Moves and follows the mouse">Live</SegmentedControl.Item>
        </SegmentedControl.Root>
        <TextField.Root id="name" size="2" placeholder="Name" aria-label="Name" value={name}
          onInput={(event) => setName(event.currentTarget.value)}
          onKeyDown={(event) => { if (event.key === "Enter") void save(); }} />
        <Button id="save" size="2" disabled={!name.trim()} onClick={save}><Save /> Save</Button>
        {touched && <Button id="back" size="2" {...neutralButton} title="Show what was there when this window opened" onClick={putBack}><Undo2 /> Put back</Button>}
        {status !== "none" && (
          <Button id="off" size="2" {...neutralButton} title="Show the desktop's other wallpaper, such as swaybg's"
            onClick={() => apply(desktop.stop, "none")}><Power /> Turn off</Button>
        )}
      </ControlBar>
      {notice && <Notice role="status" color={notice.error ? "red" : undefined} m="3"><span className={styles.error}>{notice.text}</span></Notice>}
      <div className={styles.body}>
        <Flex className={styles.list} role="listbox" aria-label="Wallpapers" direction="column" gap="1">
          <Entry icon={Grid3x3} name="Life" chosen={isNew && kind === "life"} onClick={() => choose({ options: defaults })} />
          <Entry icon={Flower2} name="Flowers" chosen={isNew && kind === "flowers"}
            onClick={() => choose({ options: { ...defaults, preset: "flowers", seed: newSeed() } })} />
          <Entry icon={Image} name="Image…" chosen={isNew && kind === "image"} onClick={() => picker.current?.click()} />
          <Entry icon={Sparkles} name="New shader" chosen={isNew && kind === "shader"}
            onClick={() => choose({ options: defaults, shader: starter })} />
          {saved.length > 0 && <Text size="1" color="gray" mt="3" mb="1">Saved</Text>}
          {saved.map((one) => (
            <Entry key={one.path} icon={Wallpaper} name={one.name} chosen={one.path === file}
              onClick={() => attempt(async () => choose(await desktop.read(one.path), one))} />
          ))}
        </Flex>
        <main className={styles.settings}>
          {kind === "flowers" && (
            <>
              <Row label="Flower">
                <Select.Root value={options.flower} onValueChange={(flower) => set({ flower })}>
                  <Select.Trigger aria-label="Flower" />
                  <Select.Content>
                    {flowers.map((flower) => <Select.Item key={flower} value={flower}>{flower[0].toUpperCase() + flower.slice(1)}</Select.Item>)}
                  </Select.Content>
                </Select.Root>
                <Button id="another" {...neutralButton} onClick={() => set({ seed: newSeed() })}><Dices /> Grow another</Button>
              </Row>
              <Range label="Spacing" value={options.spacing} min={100} max={400} unit="%" onChange={(spacing) => set({ spacing })} />
            </>
          )}
          {wall.image && <Picture ppm={wall.image} />}
          {kind === "image" && (
            <Flex gap="2">
              <Button {...neutralButton} onClick={() => picker.current?.click()}><Image /> Another image…</Button>
              <Button id="effect" {...neutralButton} onClick={() => edit({ shader: imageShader })}><Sparkles /> Draw it with a shader</Button>
            </Flex>
          )}
          {live && kind !== "image" && (
            <>
              {kind !== "flowers" && (
                <Range label="Speed" value={options.fps} min={1} max={144} unit="pictures/s" onChange={(fps) => set({ fps })} />
              )}
              <Range label="Hole at the mouse" value={options.hole} min={0} max={300} unit="px" onChange={(hole) => set({ hole })} />
            </>
          )}
          {kind === "life" && (
            <Flex><Button id="source" {...neutralButton} onClick={() => edit({ shader: life })}><Sparkles /> Edit its shader</Button></Flex>
          )}
          {kind === "shader" && (
            <TextArea id="shader" className={styles.editor} aria-label="Shader" spellcheck={false} value={wall.shader}
              onInput={(event) => edit({ shader: event.currentTarget.value })} />
          )}
          <Text size="1" color="gray">Changes show on your desktop. Drop an image or a .wall file anywhere in this window.</Text>
        </main>
      </div>
      <Flex className={styles.command} align="center" gap="3" px="3" py="2">
        {line ? (
          <>
            <Code id="command" size="2" truncate>{line}</Code>
            <Button id="copy" size="1" {...neutralButton} onClick={() => copy(line)}><Copy /> Copy</Button>
          </>
        ) : <Text size="2" color="gray">Save it to get a command that shows it.</Text>}
        <Button id="login" size="1" {...neutralButton} ml="auto" title="For niri's config.kdl. It shows whichever wallpaper you had last."
          onClick={() => copy('spawn-at-startup "md-wallpaper"')}><Copy /> Copy line for login</Button>
      </Flex>
      <input ref={picker} type="file" accept="image/*,.wall" hidden onChange={(event) => {
        const [picked] = event.currentTarget.files ?? [];
        event.currentTarget.value = "";
        if (picked) void open(picked);
      }} />
      <FileDropTarget label="Drop to show it" onDrop={({ files }) => { if (files[0]) void open(files[0]); }} />
    </DesktopTheme>
  );
}
