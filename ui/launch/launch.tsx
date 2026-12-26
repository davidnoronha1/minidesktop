// md-launch's page: the box, and what the modes answer.

import { signal } from "@aerogel/ui/signals";
import { Flex, Kbd, Text } from "@radix-ui/themes";
import { render } from "preact";
import { useLayoutEffect, useRef } from "preact/hooks";
import { Sparkles } from "lucide-preact";
import { copyText } from "../clipboard";
import { DesktopTheme } from "../DesktopTheme";
import { connectHost } from "../../launch/src/host";
import { modes } from "../../launch/src/modes";
import { getAiModel, setAiModel } from "../../launch/src/modes/ai";
import { createRouter, type Row } from "../../launch/src/router";
import { FilePreview } from "./preview/FilePreview";
import styles from "./launch.module.css";
import "../widget.css";

const input = signal("");
const rows = signal<Row[]>([]);
const selected = signal("");
const error = signal("");
const typing = signal(false);
const justFinishedTyping = signal(false);
let lastFileMeta: import("../../launch/src/mode").FileItemMeta | null = null;
const TYPING_IDLE_MS = 380;
let typingTimer: ReturnType<typeof setTimeout> | undefined;
/** Inline AI preview state when the `ai` fallback row is visible. */
const aiQuery = signal("");
// Start loading rich Markdown alongside the request. Stream plain text until it is ready.
const messageRenderer = signal<typeof import("../chat/Message").Message | null>(null);

function InlineMessage() {
  const Message = messageRenderer.value;
  return Message
    ? <Message msg={{ id: 0, role: "assistant", text: aiText.value }} streaming={aiStatus.value === "loading"} />
    : <span style={{ whiteSpace: "pre-wrap" }}>{aiText.value}</span>;
}

const aiText = signal("");
const aiStatus = signal<"idle" | "waiting" | "loading" | "done" | "error">("idle");
const aiError = signal("");
const aiModel = signal(getAiModel());
let aiReqId = 0;
let aiTimer: ReturnType<typeof setTimeout> | undefined;
/** The selection was moved by hand, so late results leave it alone. */
let moved = false;

const host = connectHost();

let aiInitialized = false;

function initAiPreview() {
  if (aiInitialized) return;
  aiInitialized = true;
  const bridge = (window as any).aerogel;
  host("chat.info", {}).then((info) => {
    if (info?.model) {
      setAiModel(info.model);
      aiModel.value = info.model;
    }
  }).catch(() => {});
  if (!bridge?.onMessage) return;
  bridge.onMessage("ai.delta", (ev: { id: number; text?: string }) => {
    if (ev.id !== aiReqId || !ev.text) return;
    aiText.value = aiText.value + ev.text;
    aiStatus.value = "loading";
  });
  bridge.onMessage("ai.done", (ev: { id: number }) => {
    if (ev.id !== aiReqId) return;
    aiStatus.value = "done";
  });
  bridge.onMessage("ai.error", (ev: { id: number; message?: string }) => {
    if (ev.id !== aiReqId) return;
    aiError.value = ev.message ?? "Failed to reach model";
    aiStatus.value = "error";
  });
}

function resetAi() {
  clearTimeout(aiTimer);
  aiTimer = undefined;
  aiReqId += 1;
  aiQuery.value = "";
  aiText.value = "";
  aiError.value = "";
  aiStatus.value = "idle";
}

function syncAiPreview(nextRows: Row[]) {
  const hasAi = nextRows.some((r) => r.mode.id === "ai");
  const raw = input.peek().trim();
  const query = raw.startsWith("@ai ") ? raw.slice(4).trim() : raw;
  if (!hasAi || query.length < 2) {
    if (aiQuery.peek() || aiStatus.peek() !== "idle") resetAi();
    return;
  }
  if (query === aiQuery.peek()) return;

  initAiPreview();
  resetAi();
  aiQuery.value = query;
  aiStatus.value = "waiting";
  const myId = aiReqId;
  const delay = query.endsWith("?") ? 450 : 1100;
  aiTimer = setTimeout(() => {
    if (myId !== aiReqId) return;
    aiStatus.value = "loading";
    if (!messageRenderer.peek()) {
      import("../chat/Message").then(({ Message }) => { messageRenderer.value = Message; })
        .catch((error) => console.warn("Could not load Markdown renderer", error));
    }
    host("chat.ask", { prompt: query, id: myId }).catch((err: Error) => {
      if (myId !== aiReqId) return;
      aiError.value = err.message;
      aiStatus.value = "error";
    });
  }, delay);
}

async function copyAiAndClose() {
  const answer = aiText.peek();
  if (!answer) {
    await openAiInChat();
    return;
  }
  if (await copyText(answer)) window.close();
  else error.value = "Could not copy answer";
}

async function openAiInChat() {
  const prompt = aiQuery.peek() || input.peek().trim();
  if (!prompt) return;
  try {
    await host("chat.open", {
      prompt,
      answer: aiText.peek() || undefined,
    });
    window.close();
  } catch (e) {
    error.value = (e as Error).message;
  }
}


const router = createRouter(modes, host, (next) => {
  rows.value = next;
  if (!moved || !next.some((row) => row.key === selected.peek())) select(next[0]?.key ?? "");
  syncAiPreview(next);
});

function finishTyping() {
  clearTimeout(typingTimer);
  typingTimer = undefined;
  if (typing.peek()) {
    typing.value = false;
    justFinishedTyping.value = true;
  }
}

function select(key: string, byHand = false) {
  selected.value = key;
  moved = byHand;
  if (byHand) {
    clearTimeout(typingTimer);
    typingTimer = undefined;
    typing.value = false;
    justFinishedTyping.value = false;
  }
}

function type(text: string, fromUser = false) {
  input.value = text;
  error.value = "";
  moved = false;
  if (fromUser) {
    typing.value = true;
    justFinishedTyping.value = false;
    clearTimeout(typingTimer);
    typingTimer = setTimeout(finishTyping, TYPING_IDLE_MS);
  } else {
    clearTimeout(typingTimer);
    typingTimer = undefined;
    typing.value = false;
    justFinishedTyping.value = false;
  }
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
    if (row?.mode.id === "ai" && index === 0) {
      await copyAiAndClose();
      return;
    }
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
    if (e.altKey && aiQuery.peek()) {
      void openAiInChat();
      return;
    }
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
      class={`md-selectable ${styles.row}`}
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

const Launcher = () => {
  const activeRow = rows.value.find((r) => r.key === selected.value);
  const currentFileMeta = activeRow?.meta?.kind === "file" ? activeRow.meta : null;
  if (!typing.value) lastFileMeta = currentFileMeta;
  const fileMeta = typing.value ? lastFileMeta : currentFileMeta;

  return (
    <div
      class={fileMeta ? `${styles.panel} ${styles.panelWide}` : styles.panel}
      onKeyDown={onKeyDown}
    >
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
        onInput={(e) => type(e.currentTarget.value, true)}
      />
      <div class={fileMeta ? styles.split : styles.single}>
        <div class={styles.resultsCol}>
          <div id="results" role="listbox" class={styles.list}>
            {rows.value
              .filter((row) => !(aiQuery.value && row.mode.id === "ai"))
              .map((row, i) => (
                <ResultRow key={row.key} id={`row-${i}`} row={row} />
              ))}
          </div>
          {aiQuery.value && (
            <div class={styles.aiCard}>
              <div class={styles.aiHeader}>
                <Sparkles size={14} class={styles.aiIcon} />
                {aiStatus.value === "loading" && <span class={styles.aiDot} aria-label="Streaming" />}
                <span class={styles.aiModel}>{aiModel.value}</span>
                <button
                  type="button"
                  class={styles.aiOpenBtn}
                  onPointerDown={(e) => e.preventDefault()}
                  onClick={() => void openAiInChat()}
                >
                  Open in md-chat <Kbd>Alt ↵</Kbd>
                </button>
              </div>
              <div class={styles.aiBody}>
                {aiStatus.value === "error"
                  ? aiError.value
                  : aiStatus.value === "waiting"
                    ? `Pause typing to ask ${aiModel.value}…`
                    : aiText.value
                      ? <InlineMessage />
                      : "Thinking…"}
              </div>
            </div>
          )}
        </div>
        {fileMeta && (
          <FilePreview
            meta={fileMeta}
            host={host}
            paused={typing.value}
            immediate={justFinishedTyping.value}
            onOpen={() => activeRow && void run(0, activeRow)}
          />
        )}
      </div>
      <Flex align="center" gap="3" px="4" py="2" className={styles.footer}>
        <Footer />
      </Flex>
    </div>
  );
};

function App() {
  return (
    <DesktopTheme layout="widget" iconSize={20} hasBackground={false}>
      <Launcher />
    </DesktopTheme>
  );
}

window.addEventListener("blur", () => window.close());

type("");
render(<App />, document.getElementById("app")!);
