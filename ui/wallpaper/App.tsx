import { TitleBar } from "@aerogel/ui";
import { Button, Code, Flex, SegmentedControl, Select, Slider, Switch, Text, TextField } from "@radix-ui/themes";
import { Check, Copy, Dices, Flower2, Grid3x3, Image, Power, Save, Sparkles, Undo2, Wallpaper } from "lucide-preact";
import hljs from "highlight.js/lib/core";
import glsl from "highlight.js/lib/languages/glsl";
import type { ComponentChildren } from "preact";
import { useEffect, useRef, useState } from "preact/hooks";
import * as desktop from "../../wallpaper/window/src/desktop";
import imageShader from "../../wallpaper/window/src/image.frag" with { type: "text" };
import starter from "../../wallpaper/window/src/starter.frag" with { type: "text" };
import { command, defaults, flowers, fromPpm, kindOf, newSeed, toPpm, unpack, wrongLine, type Options, type Wall } from "../../wallpaper/window/src/wall";
import life from "../../wallpaper/shaders/life.frag" with { type: "text" };
import { CodeEditor } from "../CodeEditor";
import { DesktopTheme } from "../DesktopTheme";
import { FileDropTarget } from "../FileDropTarget";
import { Notice } from "../Notice";
import { neutralButton } from "../controlStyles";
import styles from "./App.module.css";

hljs.registerLanguage("glsl", glsl);
const highlight = (code: string) => hljs.highlight(code, { language: "glsl", ignoreIllegals: true }).value;

/** After the last change, where each one takes starting md-wallpaper again. */
const PAUSE = 400;
/** After the last edit that shows, before it is saved as the one for next time. */
const KEEP_AFTER = 500;
/** While typing, most of what is there for a moment doesn't compile. */
const PROBLEM_AFTER = 400;

function Row({ label, children }: { label: string; children: ComponentChildren }) {
  return (
    <Flex align="center" gap="3">
      <Text size="2" color="gray" style={{ width: 130, flex: "none" }}>{label}</Text>
      {children}
    </Flex>
  );
}

function Range({ label, value, min, max, unit, stacked, onChange }: {
  label: string; value: number; min: number; max: number; unit: string;
  /** The label and the value above the slider, where there is little room beside it. */
  stacked?: boolean; onChange: (value: number) => void;
}) {
  const slider = <Slider aria-label={label} value={[value]} min={min} max={max} onValueChange={([to]) => onChange(to)} style={{ maxWidth: 280 }} />;
  if (stacked) return (
    <Flex direction="column" gap="2">
      <Flex justify="between" gap="2" style={{ maxWidth: 280 }}>
        <Text size="2" color="gray">{label}</Text>
        <Text size="2" wrap="nowrap">{value} {unit}</Text>
      </Flex>
      {slider}
    </Flex>
  );
  return (
    <Row label={label}>
      {slider}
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

/** The widest picture the preview asks for: enough for its size in the window, and quick to send. */
const PREVIEW_WIDTH = 640;
/** Words of a shader that changes by itself, which is drawn again and again. Others only when they change. */
const MOVES = /\b(time|frame|previous)\b/;

const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

/** The shader as md-wallpaper draws it, in this window only: `md-wallpaper --preview` draws the pictures on
 *  the GPU, as the browser here has none. Says what is wrong with the shader, or null once it draws. */
function ShaderPreview({ shader, image, fps, hole, onProblem, onFail }: {
  shader: string; image?: Uint8Array; fps: number; hole: number;
  onProblem: (problem: string | null) => void; onFail: (message: string) => void;
}) {
  const canvas = useRef<HTMLCanvasElement>(null);
  const latest = useRef({ shader, image, fps, hole, onProblem, onFail });
  latest.current = { shader, image, fps, hole, onProblem, onFail };
  const pointer = useRef<[number, number] | null>(null);
  /** Moved since the last picture. */
  const moved = useRef(false);

  useEffect(() => {
    let stopped = false;
    const started = performance.now();
    void (async () => {
      let frame = 0, last = 0;
      /** The shader of the last picture, or the one found wrong. */
      let drawn: string | null = null, wrong: string | null = null;
      let sent: Uint8Array | undefined, reported: string | null | undefined;
      const report = (problem: string | null) => {
        if (problem !== reported) latest.current.onProblem(problem);
        reported = problem;
      };
      while (!stopped) {
        const { shader, image, fps, hole } = latest.current;
        const element = canvas.current;
        const changed = shader !== drawn || image !== sent;
        const due = 1000 / Math.max(1, fps) - (performance.now() - last);
        if (!element || document.hidden || shader === wrong && image === sent ||
            !changed && (due > 0 || !MOVES.test(shader) && !moved.current)) {
          await sleep(changed || document.hidden ? 100 : Math.max(due, 16));
          continue;
        }
        // As many pixels as it shows, at most PREVIEW_WIDTH across, in the shape of the screen.
        const width = Math.min(PREVIEW_WIDTH, Math.round(element.clientWidth * devicePixelRatio));
        const height = Math.round(width * screen.height / screen.width);
        if (element.width !== width || element.height !== height) Object.assign(element, { width, height });
        if (changed) frame = 0;
        const scale = width / (screen.width * devicePixelRatio);
        last = performance.now();
        moved.current = false;
        try {
          const answer = await desktop.preview({
            shader, width, height, frame, seconds: (last - started) / 1000,
            pointer: pointer.current && [pointer.current[0] * width, pointer.current[1] * height],
            hole: Math.round(hole * scale),
          }, image !== sent ? image ?? new Uint8Array(0) : undefined);
          sent = image;
          if ("problem" in answer) {
            wrong = shader;
            drawn = null;
            report(answer.problem);
            continue;
          }
          wrong = null;
          drawn = shader;
          report(null);
          const { pixels } = answer;
          element.getContext("2d")!.putImageData(new ImageData(new Uint8ClampedArray(pixels.buffer as ArrayBuffer, pixels.byteOffset, pixels.length), width, height), 0, 0);
          frame++;
        } catch (err) {
          latest.current.onFail((err as Error).message || String(err));
          await sleep(2000);
        }
      }
    })();
    return () => { stopped = true; };
  }, []);

  /** As a fraction of its size, as the picture's pixels may not be the ones on the screen. */
  function track(event: MouseEvent) {
    const box = canvas.current!.getBoundingClientRect();
    pointer.current = [(event.clientX - box.left) / box.width, (event.clientY - box.top) / box.height];
    moved.current = true;
  }

  return (
    <canvas id="preview" ref={canvas} className={styles.preview} aria-label="Preview"
      onMouseMove={track} onMouseLeave={() => { pointer.current = null; moved.current = true; }} />
  );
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
  /** What is wrong with the shader. */
  const [problem, setProblem] = useState<string | null>(null);
  /** What the desktop had when this window opened. */
  const [before, setBefore] = useState<{ wall: Wall | null; status: desktop.Status } | null>(null);
  const [touched, setTouched] = useState(false);
  /** Every change goes to the desktop at once, as it is made. Otherwise only with Apply. */
  const [applyLive, setApplyLive] = useState(false);
  /** `wall`, or the mode, isn't on the desktop. */
  const [pending, setPending] = useState(false);
  const picker = useRef<HTMLInputElement>(null);
  const timer = useRef<ReturnType<typeof setTimeout>>(undefined);
  const queue = useRef<Promise<void>>(Promise.resolve());
  const newest = useRef(0);
  /** `wall` isn't on the desktop: too new, or its shader is wrong. */
  const unshown = useRef(false);
  /** What this window knows to be on the desktop, live. */
  const running = useRef<Wall | null>(null);
  /** On the desktop, but not yet the one for next time. */
  const unkept = useRef<Wall | null>(null);
  const keeper = useRef<ReturnType<typeof setTimeout>>(undefined);
  const complaint = useRef<ReturnType<typeof setTimeout>>(undefined);
  /** Something was chosen or changed here. */
  const chosen = useRef(false);

  function mark(unapplied: boolean) {
    unshown.current = unapplied;
    setPending(unapplied);
  }

  async function attempt(step: () => Promise<void>) {
    try {
      await step();
    } catch (err) {
      setNotice({ text: (err as Error).message || String(err), error: true });
    }
  }

  useEffect(() => {
    void attempt(async () => {
      const [last, now, files] = await Promise.all([desktop.last(), desktop.status(), desktop.list()]);
      // Unless something was chosen meanwhile.
      if (!chosen.current) {
        if (last) setWall(last);
        setLive(now === "live");
      }
      setBefore({ wall: last, status: now });
      setStatus(now);
      if (now === "live") running.current = last;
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
        if (turn !== newest.current) return;
        setNotice(null);
        complain(null);
      } catch (err) {
        if (turn !== newest.current) return;
        const { message } = err as Error;
        if (wrongLine(message)) complain(message);
        else setNotice({ text: message, error: true });
      }
    });
  }

  function complain(message: string | null) {
    clearTimeout(complaint.current);
    // At once if there already is one, so that it keeps up.
    complaint.current = setTimeout(() => setProblem(message), message && !problem ? PROBLEM_AFTER : 0);
  }

  async function put(next: Wall, moving: boolean) {
    clearTimeout(keeper.current);
    await desktop.show(next, moving);
    unkept.current = null;
    running.current = moving ? next : null;
    mark(false);
  }

  /** In the wallpaper that runs, which takes milliseconds, if it can. */
  async function change(next: Wall) {
    if (!await desktop.edit(next)) return put(next, true);
    running.current = unkept.current = next;
    mark(false);
    clearTimeout(keeper.current);
    keeper.current = setTimeout(() => { queue.current = queue.current.then(() => attempt(keep)); }, KEEP_AFTER);
  }

  async function keep() {
    clearTimeout(keeper.current);
    const next = unkept.current;
    unkept.current = null;
    if (next) await desktop.keep(next);
  }

  /** In this window, and on the desktop too with "Apply live". */
  function show(next: Wall, pause = 0, moving = live) {
    chosen.current = true;
    setWall(next);
    clearTimeout(timer.current);
    mark(true);
    if (applyLive) send(next, pause, moving);
  }

  function send(next: Wall, pause: number, moving: boolean) {
    clearTimeout(timer.current);
    const drawn = (one: Wall) => ["life", "shader"].includes(kindOf(one));
    const now = running.current;
    if (moving && now && drawn(now) && drawn(next) && now.image === next.image) apply(() => change(next), "live");
    else timer.current = setTimeout(() => apply(() => put(next, moving), moving ? "live" : "still"), pause);
  }

  function choose(next: Wall, from: desktop.SavedWall | null = null, moving = live) {
    setFile(from?.path ?? null);
    setName(from?.name ?? "");
    setEdited(false);
    complain(null);
    setLive(moving);
    show(next, 0, moving);
  }

  function edit(change: Partial<Wall>, moving = live) {
    setEdited(true);
    setLive(moving);
    show({ ...wall, ...change }, PAUSE, moving);
  }
  const set = (change: Partial<Options>) => edit({ options: { ...wall.options, ...change } });

  function setMode(next: boolean) {
    chosen.current = true;
    setLive(next);
    if (!applyLive) return mark(true);
    // Without a change to show, still keeps the picture that is on the screen.
    apply(async () => {
      await keep();
      if (unshown.current && !problem) return put(wall, next);
      const shown = running.current;
      await desktop.showLast(next);
      running.current = next ? shown ?? (problem ? null : wall) : null;
    }, next ? "live" : "still");
  }

  function setApplying(on: boolean) {
    setApplyLive(on);
    if (on && unshown.current) send(wall, 0, live);
  }

  function putBack() {
    const { wall: old, status: was } = before!;
    setFile(null);
    setName("");
    setEdited(false);
    setWall(old ?? { options: defaults });
    setLive(was === "live");
    mark(false);
    complain(null);
    apply(async () => {
      clearTimeout(keeper.current);
      unkept.current = null;
      running.current = null;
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
      <TitleBar title="Wallpaper" start={<Wallpaper aria-hidden="true" />}>
        <SegmentedControl.Root size="1" value={live ? "live" : "still"} onValueChange={(to) => setMode(to === "live")}>
          <SegmentedControl.Item value="still" title="Drawn once, in a few MB of memory">Still</SegmentedControl.Item>
          <SegmentedControl.Item value="live" title="Moves and follows the mouse">Live</SegmentedControl.Item>
        </SegmentedControl.Root>
        <TextField.Root id="name" size="1" placeholder="Name" aria-label="Name" value={name}
          onInput={(event) => setName(event.currentTarget.value)}
          onKeyDown={(event) => { if (event.key === "Enter") void save(); }} />
        <Button id="save" size="1" {...neutralButton} disabled={!name.trim()} onClick={save}><Save /> Save</Button>
        <Text as="label" size="1" wrap="nowrap" title="Put every change on the desktop as it is made">
          <Flex gap="1" align="center"><Switch id="apply-live" size="1" checked={applyLive} onCheckedChange={setApplying} /> Apply live</Flex>
        </Text>
        {!applyLive && (
          <Button id="apply" size="1" disabled={!pending || !!problem} title="Put it on the desktop" onClick={() => send(wall, 0, live)}>
            <Check /> Apply
          </Button>
        )}
        {touched && <Button id="back" size="1" {...neutralButton} title="Show what was there when this window opened" onClick={putBack}><Undo2 /> Put back</Button>}
        {status !== "none" && (
          <Button id="off" size="1" {...neutralButton} title="Show the desktop's other wallpaper, such as swaybg's"
            onClick={() => apply(async () => { await keep(); running.current = null; await desktop.stop(); }, "none")}><Power /> Turn off</Button>
        )}
      </TitleBar>
      {notice && <Notice role="status" color={notice.error ? "red" : undefined} m="3"><span className={styles.error}>{notice.text}</span></Notice>}
      <div className={styles.body}>
        <Flex className={styles.list} role="listbox" aria-label="Wallpapers" direction="column" gap="1">
          <Entry icon={Grid3x3} name="Life" chosen={isNew && kind === "life"} onClick={() => choose({ options: defaults })} />
          <Entry icon={Flower2} name="Flowers" chosen={isNew && kind === "flowers"}
            onClick={() => choose({ options: { ...defaults, preset: "flowers", seed: newSeed() } })} />
          <Entry icon={Image} name="Image…" chosen={isNew && kind === "image"} onClick={() => picker.current?.click()} />
          <Entry icon={Sparkles} name="New shader" chosen={isNew && kind === "shader"}
            onClick={() => choose({ options: defaults, shader: starter }, null, true)} />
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
          {kind === "image" && <Picture ppm={wall.image!} />}
          {kind === "image" && (
            <Flex gap="2">
              <Button {...neutralButton} onClick={() => picker.current?.click()}><Image /> Another image…</Button>
              <Button id="effect" {...neutralButton} onClick={() => edit({ shader: imageShader }, true)}><Sparkles /> Draw it with a shader</Button>
            </Flex>
          )}
          {(kind === "life" || kind === "shader") ? (
            <Flex gap="4" align="start">
              <ShaderPreview shader={wall.shader ?? life} image={wall.image} fps={live ? options.fps : 60} hole={live ? options.hole : 0}
                onProblem={complain} onFail={(text) => setNotice({ text: `No preview: ${text}`, error: true })} />
              {live && (
                <Flex direction="column" gap="4" flexGrow="1" minWidth="0">
                  <Range stacked label="Speed" value={options.fps} min={1} max={144} unit="pictures/s" onChange={(fps) => set({ fps })} />
                  <Range stacked label="Hole at the mouse" value={options.hole} min={0} max={300} unit="px" onChange={(hole) => set({ hole })} />
                </Flex>
              )}
            </Flex>
          ) : live && kind === "flowers" && (
            <Range label="Hole at the mouse" value={options.hole} min={0} max={300} unit="px" onChange={(hole) => set({ hole })} />
          )}
          {kind === "life" && (
            <Flex><Button id="source" {...neutralButton} onClick={() => edit({ shader: life }, true)}><Sparkles /> Edit its shader</Button></Flex>
          )}
          {kind === "shader" && (
            <div className={styles.shader}>
              <CodeEditor id="shader" label="Shader" value={wall.shader!} highlight={highlight}
                wrong={problem ? wrongLine(problem) : null} onChange={(shader) => edit({ shader })} />
              <Text id="problem" role="status" size="1" className={styles.problem} data-wrong={!!problem || undefined}>
                {problem ?? (pending && !applyLive ? "It compiles. Apply puts it on your desktop." : "It compiles, and is on your desktop.")}
              </Text>
            </div>
          )}
          <Text size="1" color="gray">
            {applyLive ? "Changes show on your desktop as you make them." : "Nothing on your desktop changes until you press Apply."}
            {" "}Drop an image or a .wall file anywhere in this window.
          </Text>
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
