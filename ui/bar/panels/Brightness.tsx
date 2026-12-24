import { Code, Flex, IconButton, SegmentedControl, Slider, Text } from "@radix-ui/themes";
import { Check, Sun } from "lucide-preact";
import { call, keyboardLevels, state } from "../../../bar/src/common";
import { Empty, Panel, Section, useSlider } from "./Panel";

const EFFECTS = ["static", "breathing", "cycle", "strobe"];
const COLORS = [0xffffff, 0xff0000, 0xff8000, 0xffff00, 0x00ff00, 0x00ffff, 0x0040ff, 0xa000ff];

function Screen({ percent }: { percent: number }) {
  const [at, slider] = useSlider(percent, 1, 100, (v) => call("sysinfo.brightness", v));
  return (
    <Flex align="center" gap="3">
      <Sun />
      <Slider {...slider} />
      <Text size="2">{at}%</Text>
    </Flex>
  );
}

function KeyboardLevel({ keyboard: k }: any) {
  const levels = keyboardLevels(k.max);
  const distance = ([, level]: [string, number]) => Math.abs(level - k.level);
  const nearest = levels.reduce((a, b) => (distance(b) < distance(a) ? b : a));
  return (
    <SegmentedControl.Root
      size="1"
      value={String(nearest[1])}
      onValueChange={(level) => call("sysinfo.keyboard_level", Number(level))}
    >
      {levels.map(([name, level]) => (
        <SegmentedControl.Item key={name} value={String(level)}>
          {name}
        </SegmentedControl.Item>
      ))}
    </SegmentedControl.Root>
  );
}

function KeyboardColor({ keyboard: k }: any) {
  const set = (effect: string, color: number) => call("sysinfo.keyboard_effect", { effect, color });
  return (
    <>
      <SegmentedControl.Root size="1" value={k.effect ?? ""} onValueChange={(name) => set(name, k.color)}>
        {EFFECTS.map((name) => (
          <SegmentedControl.Item key={name} value={name}>
            {name[0].toUpperCase() + name.slice(1)}
          </SegmentedControl.Item>
        ))}
      </SegmentedControl.Root>
      <Flex justify="between">
        {COLORS.map((color) => {
          const css = `#${color.toString(16).padStart(6, "0")}`;
          const chosen = k.effect !== null && k.color === color;
          return (
            <IconButton
              key={color}
              size="1"
              radius="full"
              title={css}
              aria-pressed={chosen}
              style={{ background: css, color: "black" }}
              onClick={() => set(k.effect ?? "static", color)}
            >
              {chosen && <Check />}
            </IconButton>
          );
        })}
      </Flex>
    </>
  );
}

function Keyboard() {
  const keyboard = state.keyboard.value;
  if (!keyboard) return null;
  return (
    <Section title="Keyboard">
      <Flex direction="column" gap="3">
        <KeyboardLevel keyboard={keyboard} />
        {keyboard.rgb === "ready" && <KeyboardColor keyboard={keyboard} />}
      </Flex>
      {keyboard.rgb === "locked" && (
        <Empty>
          Effects and colour need a one-time permission: run{" "}
          <Code style={{ userSelect: "text" }}>sudo make kbd-rules</Code> in minidesktop/bar.
        </Empty>
      )}
    </Section>
  );
}

export function Brightness() {
  const backlight = state.backlight.value;
  if (backlight === undefined) return <Panel title="Brightness" />;
  return (
    <Panel title="Brightness">
      {backlight ? <Screen percent={backlight.percent} /> : <Empty>No backlight.</Empty>}
      <Keyboard />
    </Panel>
  );
}
