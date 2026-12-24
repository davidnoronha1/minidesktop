// md-launch's page: the box, and what the modes answer.

import { signal } from "@aerogel/ui/signals";
import { Flex, Kbd, Text } from "@radix-ui/themes";
import { LucideProvider } from "lucide-preact";
import { render } from "preact";
import { useLayoutEffect, useRef } from "preact/hooks";
import { DesktopTheme } from "../../../ui/DesktopTheme";
import { connectHost } from "./host";
import { modes } from "./modes";
import { createRouter, type Row } from "./router";
import styles from "./launch.module.css";
import "./page.css";

const input = signal("");
const rows = signal<Row[]>([]);
const selected = signal("");
const error = signal("");
/** The selection was moved by hand, so late results leave it alone. */
let moved = false;

const router = createRouter(modes, connectHost(), (next) => {
  rows.value = next;
  if (!moved || !next.some((row) => row.key === selected.peek())) select(next[0]?.key ?? "");
});

function select(key: string, byHand = false) {
  selected.value = key;
  moved = byHand;
}

function type(text: string) {
  input.value = text;
  error.value = "";
  moved = false;
  router.search(text);
}

let busy = false;

/** Runs an action of the selected row, or of `row`. */
async function run(index: number, row?: Row) {
  if (busy) return;
  busy = true;
  try {
    if (!row) await router.ready();
    row ??= rows.peek().find((r) => r.key === selected.peek());
    const action = row?.actions[index];
    if (!action) return;
    const next = await action.run();
    if (next) type(next.input);
    else window.close();
  } catch (e) {
    error.value = (e as Error).message;
  } finally {
    busy = false;
  }
}

function move(by: number) {
  const list = rows.peek();
  if (!list.length) return;
  const at = list.findIndex((row) => row.key === selected.peek());
  select(list[(at + by + list.length) % list.length].key, true);
}

function onKeyDown(e: KeyboardEvent) {
  if (e.isComposing) return;
  if (e.key === "Enter") {
    e.preventDefault();
    run(e.ctrlKey ? 1 : 0);
  } else if (e.key === "ArrowDown" || e.key === "ArrowUp") {
    e.preventDefault();
    move(e.key === "ArrowDown" ? 1 : -1);
  } else if (e.key === "Escape") {
    e.preventDefault();
    window.close();
  }
}

function ResultRow({ row, id }: { row: Row; id: string }) {
  const active = row.key === selected.value;
  const element = useRef<HTMLDivElement>(null);
  useLayoutEffect(() => {
    if (active) element.current?.scrollIntoView({ block: "nearest" });
  }, [active]);
  return (
    <div
      ref={element}
      id={id}
      role="option"
      aria-selected={active}
      class={styles.row}
      // Not mouseenter: that also happens when rows move under a pointer that rests.
      onPointerMove={() => active || select(row.key, true)}
      // Keeps the keyboard in the box.
      onPointerDown={(e) => e.preventDefault()}
      onClick={() => run(0, row)}
    >
      <span class={styles.icon}>{row.icon ?? row.mode.icon}</span>
      <Text size="3" truncate>
        {row.title}
      </Text>
      <Text size="2" color="gray" truncate className={styles.subtitle}>
        {row.subtitle}
      </Text>
    </div>
  );
}

function Footer() {
  if (error.value) return <Text size="1" color="red">{error.value}</Text>;
  const row = rows.value.find((r) => r.key === selected.value);
  return (
    <>
      <Text size="1" color="gray">{row?.mode.name}</Text>
      <Flex gap="3" ml="auto">
        {row?.actions.map((action, i) => action && (
          <Text key={i} size="1" color="gray">
            {action.label} <Kbd>{i ? "Ctrl ↵" : "↵"}</Kbd>
          </Text>
        ))}
      </Flex>
    </>
  );
}

const Launcher = () => (
  <div class={styles.panel} onKeyDown={onKeyDown}>
    <input
      ref={(input) => input?.focus()}
      class={styles.input}
      placeholder="Open, calculate or search"
      spellcheck={false}
      autocomplete="off"
      role="combobox"
      aria-expanded="true"
      aria-controls="results"
      aria-activedescendant={`row-${rows.value.findIndex((row) => row.key === selected.value)}`}
      value={input.value}
      onInput={(e) => type(e.currentTarget.value)}
    />
    <div id="results" role="listbox" class={styles.list}>
      {rows.value.map((row, i) => (
        <ResultRow key={row.key} id={`row-${i}`} row={row} />
      ))}
    </div>
    <Flex align="center" gap="3" px="4" py="2" className={styles.footer}>
      <Footer />
    </Flex>
  </div>
);

function App() {
  return (
    <DesktopTheme hasBackground={false}>
      <LucideProvider size={20}>
        <Launcher />
      </LucideProvider>
    </DesktopTheme>
  );
}

window.addEventListener("blur", () => window.close());

type("");
render(<App />, document.getElementById("app")!);