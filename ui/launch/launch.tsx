// md-launch's page: the box, and what the modes answer.

import { signal } from "@aerogel/ui/signals";
import { Flex, Kbd, Text } from "@radix-ui/themes";
import { type ComponentChildren, Fragment, render } from "preact";
import { useLayoutEffect, useRef } from "preact/hooks";
import { Search, Sparkles } from "lucide-preact";
import { copyText } from "../../md-shared/ui/clipboard";
import { DesktopTheme } from "../DesktopTheme";
import { WaitingText } from "../WaitingText";
import SpotlightCard from "../bits/SpotlightCard";
import StarBorder from "../bits/StarBorder";
import { connectHost } from "../../launch/src/host";
import { modes } from "../../launch/src/modes";
import { getAiModel, setAiModel } from "../../launch/src/modes/ai";
import { matchMentionPrefix } from "../../launch/src/modes/mentions";
import { createRouter, type Row } from "../../launch/src/router";
import { ClipboardPreview } from "./preview/ClipboardPreview";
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
const aiStatusMessage = signal("");
const aiStatusDetail = signal("");
const aiElapsed = signal(0);
const aiError = signal("");
const aiModel = signal(getAiModel());
let aiReqId = 0;
let aiTimer: ReturnType<typeof setTimeout> | undefined;
let aiElapsedTimer: ReturnType<typeof setInterval> | undefined;
let aiStartedAt = 0;

function formatAiError(raw: string): string {
  switch (raw) {
    case "MissingNvidiaApiKey": return "Missing API key (~/.config/md-chat/provider.json)";
    case "InvalidNvidiaApiKey": return "Invalid API key";
    case "NvidiaAuthenticationFailed": return "Authentication failed — check your API key";
    case "ModelNotFound": return "Model or endpoint not found (HTTP 404)";
    case "RateLimited": return "Rate limited by provider (HTTP 429)";
    case "EmptyReply": return "Model returned an empty reply";
    case "IncompleteResponse": return "Connection closed before reply finished";
    case "NvidiaRequestFailed": return "Provider request failed";
    default: return raw || "Failed to reach model";
  }
}

function stopElapsedTimer() {
  clearInterval(aiElapsedTimer);
  aiElapsedTimer = undefined;
}

function startElapsedTimer() {
  stopElapsedTimer();
  aiStartedAt = Date.now();
  aiElapsed.value = 0;
  aiElapsedTimer = setInterval(() => {
    aiElapsed.value = Math.floor((Date.now() - aiStartedAt) / 1000);
  }, 500);
}
/** The selection was moved by hand, so late results leave it alone. */
let moved = false;

const host = connectHost();

let aiInitialized = false;

function initAiPreview() {
  if (aiInitialized) return;
  aiInitialized = true;
  const bridge = (window as any).aerogel;
  host("ai.init", {}).then((info) => {
    if (info?.model) {
      setAiModel(info.model);
      aiModel.value = info.model;
    }
  }).catch(() => {});
  if (!bridge?.onMessage) return;
  bridge.onMessage("ai.status", (ev: { id: number; stage?: string; message?: string; detail?: string }) => {
    if (ev.id !== aiReqId) return;
    if (ev.message) aiStatusMessage.value = ev.message;
    if (ev.detail !== undefined) aiStatusDetail.value = ev.detail;
  });
  bridge.onMessage("ai.delta", (ev: { id: number; text?: string }) => {
    if (ev.id !== aiReqId || !ev.text) return;
    if (!aiText.peek()) {
      stopElapsedTimer();
      aiStatusDetail.value = "";
    }
    aiText.value = aiText.value + ev.text;
    aiStatus.value = "loading";
  });
  bridge.onMessage("ai.done", (ev: { id: number }) => {
    if (ev.id !== aiReqId) return;
    stopElapsedTimer();
    aiStatus.value = "done";
  });
  bridge.onMessage("ai.error", (ev: { id: number; message?: string }) => {
    if (ev.id !== aiReqId) return;
    stopElapsedTimer();
    aiError.value = formatAiError(ev.message ?? "");
    aiStatus.value = "error";
  });
}

function resetAi() {
  if (aiStatus.peek() === "loading") void host("ai.cancel", { id: aiReqId }).catch(() => {});
  clearTimeout(aiTimer);
  aiTimer = undefined;
  stopElapsedTimer();
  aiReqId += 1;
  aiQuery.value = "";
  aiText.value = "";
  aiStatusMessage.value = "";
  aiStatusDetail.value = "";
  aiElapsed.value = 0;
  aiError.value = "";
  aiStatus.value = "idle";
}

function syncAiPreview(nextRows: Row[]) {
  const hasAi = nextRows.some((r) => r.mode.id === "ai");
  const raw = input.peek();
  const query = raw.startsWith("@ai ") ? raw.slice(4).trim() : raw.trim();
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
    aiStatusMessage.value = "Starting request…";
    aiStatusDetail.value = "";
    startElapsedTimer();
    if (!messageRenderer.peek()) {
      import("../chat/Message").then(({ Message }) => { messageRenderer.value = Message; })
        .catch((error) => console.warn("Could not load Markdown renderer", error));
    }
    host("ai.send", { prompt: query, id: myId }).catch((err: Error) => {
      if (myId !== aiReqId) return;
      stopElapsedTimer();
      aiError.value = formatAiError(err.message);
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

/** Runs an action of the selected row, or of `row`: the one for Enter, Ctrl+Enter or a right click. */
async function run(index: number | "menu", row?: Row) {
  if (busy) return;
  busy = true;
  try {
    if (!row) await router.ready();
    row ??= rows.peek().find((r) => r.key === selected.peek());
    if (row?.mode.id === "ai" && index === 0) {
      await copyAiAndClose();
      return;
    }
    const action = index === "menu" ? row?.menu : row?.actions[index];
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
  } else if (e.key === "Tab") {
    const row = rows.peek().find((r) => r.key === selected.peek());
    if (row && (row.mode.id === "mentions" || row.actions[0]?.label === "Choose")) {
      e.preventDefault();
      void run(0, row);
    }
  } else if (e.key === "ArrowDown" || e.key === "ArrowUp") {
    e.preventDefault();
    move(e.key === "ArrowDown" ? 1 : -1);
  } else if (e.key === "Escape") {
    e.preventDefault();
    window.close();
  }
}

function modeAccentKey(row: Row): string {
  return row.mode.id === "mentions" && row.id !== "unknown" ? row.id : row.mode.id;
}

function rowTypeLabel(row: Row): string | null {
  switch (row.mode.id) {
    case "windows": return "Window";
    case "tabs": return "Tab";
    case "apps": return "App";
    case "actions": return "Action";
    case "files": return row.meta?.kind === "file" && row.meta.fileKind === "directory" ? "Folder" : "File";
    case "clipboard": return "Clip";
    case "math": return "Calc";
    case "bangs": return "Site";
    case "ai": return "AI";
    case "web": return "Web";
    default: return null;
  }
}

interface RowGroup {
  modeId: string;
  name: string;
  startIndex: number;
}

/** Groups visible rows when there are 2+ modes arranged in contiguous runs. */
function computeGroups(visible: Row[]): Map<number, RowGroup> {
  const headers = new Map<number, RowGroup>();
  if (visible.length < 2) return headers;
  const seen = new Set<string>();
  const runs: RowGroup[] = [];
  for (let i = 0; i < visible.length; i++) {
    const mode = visible[i].mode;
    const prev = runs[runs.length - 1];
    if (prev && prev.modeId === mode.id) continue;
    // If a mode repeats after another mode, results are interleaved — skip headers
    // and let per-row icons and type labels distinguish them without clutter.
    if (seen.has(mode.id)) return new Map();
    seen.add(mode.id);
    runs.push({ modeId: mode.id, name: mode.name, startIndex: i });
  }
  if (runs.length < 2) return headers;
  for (const run of runs) headers.set(run.startIndex, run);
  return headers;
}

function GroupHeader({ group }: { group: RowGroup }) {
  return (
    <div
      role="presentation"
      class={styles.groupHeader}
      data-mode={group.modeId}
    >
      <span class={styles.groupLabel}>{group.name}</span>
    </div>
  );
}

function ResultRow({ row, id }: { row: Row; id: string }) {
  const active = row.key === selected.value;
  const accent = modeAccentKey(row);
  const badge = rowTypeLabel(row);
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
      data-mode={accent}
      data-result-mode={row.mode.id}
      class={`md-selectable ${styles.row}`}
      // Not mouseenter: that also happens when rows move under a pointer that rests.
      onPointerMove={() => active || select(row.key, true)}
      // Keeps the keyboard in the box.
      onPointerDown={(e) => e.preventDefault()}
      onClick={() => run(0, row)}
      onContextMenu={(e) => {
        e.preventDefault();
        if (row.menu) void run("menu", row);
      }}
    >
      <span class={styles.icon}>{row.icon ?? row.mode.icon}</span>
      <span class={styles.rowText}>
        <Text size="3" truncate className={styles.rowTitle}>
          {row.title}
        </Text>
        <Text size="2" color="gray" truncate className={styles.subtitle}>
          {row.subtitle}
        </Text>
      </span>
      {badge && (
        <span data-kind-badge="true" class={styles.kindBadge}>
          {badge}
        </span>
      )}
    </div>
  );
}

function Footer() {
  if (error.value) return <Text size="1" color="red">{error.value}</Text>;
  const row = rows.value.find((r) => r.key === selected.value);
  return (
    <>
      {row && (
        <span class={styles.footerMode} data-mode={modeAccentKey(row)}>
          {row.mode.icon && <span class={styles.footerModeIcon} aria-hidden="true">{row.mode.icon}</span>}
          <span>{row.mode.name}</span>
        </span>
      )}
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

/** The AI's card. A light runs around it until the answer starts. */
const AiCard = ({ thinking, children }: { thinking: boolean; children: ComponentChildren }) =>
  thinking
    ? (
      <StarBorder
        as="div"
        className={`${styles.aiCard} ${styles.thinking}`}
        color="#c084fc"
        trailColor="#6d7fd6"
        radius={10}
        thickness={1.5}
        duration={3}
        sparkle={false}
        hover="none"
        clickPulse={false}
      >
        {children}
      </StarBorder>
    )
    : <div class={styles.aiCard}>{children}</div>;

const Launcher = () => {
  const activeRow = rows.value.find((r) => r.key === selected.value);
  const currentFileMeta = activeRow?.meta?.kind === "file" ? activeRow.meta : null;
  if (!typing.value) lastFileMeta = currentFileMeta;
  const fileMeta = typing.value ? lastFileMeta : currentFileMeta;
  const clipboardMeta = activeRow?.meta?.kind === "clipboard" ? activeRow.meta : null;
  const hasPreview = !!(clipboardMeta || fileMeta);
  const mention = matchMentionPrefix(input.value, modes);
  const leadingSpaces = mention ? (/^\s*/.exec(input.value)?.[0] ?? "") : "";
  const visibleRows = rows.value.filter((row) => !(aiQuery.value && row.mode.id === "ai"));
  const groups = computeGroups(visibleRows);
  const activeIndex = visibleRows.findIndex((row) => row.key === selected.value);

  return (
    <SpotlightCard
      className={hasPreview ? `${styles.panel} ${styles.panelWide}` : styles.panel}
      spotlightColor="#a4b5ff"
      spotlightSize={320}
      borderGlow={0}
      flare={false}
      style={{ "--spotlight-card-border": "color-mix(in srgb, var(--md-line) 82%, transparent)" }}
      onKeyDown={onKeyDown}
    >
      <div class={styles.inputWrap}>
        <span class={styles.searchIcon} aria-hidden="true">
          <Search size={17} />
        </span>
        <div class={styles.inputField}>
          {mention && (
            <div class={styles.inputMirror} aria-hidden="true">
              {leadingSpaces}
              <span
                class={styles.mentionHighlight}
                data-mode={mention.mode.id}
                data-active={mention.active ? "true" : "false"}
              >
                {mention.token}
              </span>
            </div>
          )}
          <input
            ref={(el) => el?.focus()}
            class={styles.input}
            placeholder="Open, calculate or search — try @ or !"
            spellcheck={false}
            autocomplete="off"
            role="combobox"
            aria-expanded="true"
            aria-controls="results"
            aria-activedescendant={activeIndex >= 0 ? `row-${activeIndex}` : undefined}
            value={input.value}
            onInput={(e) => type(e.currentTarget.value, true)}
            // The spotlight would stay on the box, which always has the keyboard.
            onFocusIn={(e) => e.stopPropagation()}
          />
        </div>
        {mention && !mention.active && (
          <span class={styles.mentionHint}>
            <Kbd>↵</Kbd> {mention.mode.name}
          </span>
        )}
      </div>
      <div class={hasPreview ? styles.split : styles.single}>
        <div class={styles.resultsCol}>
          <div id="results" role="listbox" class={styles.list}>
            {visibleRows.map((row, i) => {
              const group = groups.get(i);
              return (
                <Fragment key={row.key}>
                  {group && <GroupHeader group={group} />}
                  <ResultRow id={`row-${i}`} row={row} />
                </Fragment>
              );
            })}
          </div>
          {aiQuery.value && (
            <AiCard thinking={aiStatus.value === "loading" && !aiText.value}>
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
                  ? <span class={styles.aiError}>{aiError.value}</span>
                  : aiStatus.value === "waiting"
                    ? <span class={styles.aiStatusLine}>{`Pause typing to ask ${aiModel.value}…`}</span>
                    : aiText.value
                      ? <InlineMessage />
                      : (
                        <div class={styles.aiStatusBlock}>
                          <div class={styles.aiStatusLine}>
                            <WaitingText>{aiStatusMessage.value || "Thinking…"}</WaitingText>
                            {aiElapsed.value > 0 && <span class={styles.aiElapsed}>{aiElapsed.value}s</span>}
                          </div>
                          {aiStatusDetail.value && (
                            <div class={styles.aiReasoning}>{aiStatusDetail.value}</div>
                          )}
                          {aiElapsed.value >= 5 && !aiStatusDetail.value && (
                            <div class={styles.aiReasoning}>Model is taking longer than usual…</div>
                          )}
                        </div>
                      )}
              </div>
            </AiCard>
          )}
        </div>
        {clipboardMeta ? (
          <ClipboardPreview key={clipboardMeta.id} id={clipboardMeta.id} mime={clipboardMeta.mime} host={host} />
        ) : fileMeta && (
          <FilePreview
            meta={fileMeta}
            host={host}
            paused={typing.value}
            immediate={justFinishedTyping.value}
            onOpen={() => activeRow && void run(0, activeRow)}
          />
        )}
      </div>
      <Flex align="center" gap="3" px="3" py="1" className={styles.footer}>
        <Footer />
      </Flex>
    </SpotlightCard>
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

render(<App />, document.getElementById("app")!);

void host("startup.query", {}).catch(() => "").then((query) => {
  const keepExact = modes.some((m) => m.activateOnPrefix && m.prefix?.trimEnd() === query);
  if (!input.peek()) type(query && !keepExact ? `${query} ` : query);
});
