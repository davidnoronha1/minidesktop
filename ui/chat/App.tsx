import { cx, TitleBar } from "@aerogel/ui";
import "highlight.js/styles/github-dark.css";
import "katex/dist/katex.min.css";
import { ArrowUp, Sparkles } from "lucide-preact";
import { render } from "preact";
import { useEffect, useLayoutEffect, useRef, useState } from "preact/hooks";
import { busy, messages, providerName, sendPrompt, startChat } from "../../chat/src/app";
import { Backdrop, behind } from "../Backdrop";
import GhostFibers from "../bits/GhostFibers";
import { DesktopTheme } from "../DesktopTheme";
import { WaitingText } from "../WaitingText";
import { Message } from "./Message";
import styles from "./chat.module.css";

const starters = [
  "Explain quicksort with a diagram",
  "Derive Euler’s identity",
  "Compare memory management in Zig and Rust",
];

function useTranscriptScroll() {
  const list = useRef<HTMLDivElement>(null);
  const column = useRef<HTMLDivElement>(null);

  useLayoutEffect(() => {
    const view = list.current!;
    const reduced = matchMedia("(prefers-reduced-motion: reduce)");
    let following = true;
    let previous = 0;
    let frame = 0;

    function follow() {
      frame = 0;
      if (!following) return;
      const bottom = view.scrollHeight - view.clientHeight;
      const gap = bottom - view.scrollTop;
      if (reduced.matches || gap < 4) {
        view.scrollTop = bottom;
      } else {
        view.scrollTop += gap * 0.3;
        frame = requestAnimationFrame(follow);
      }
      previous = view.scrollTop;
    }

    function onScroll() {
      if (view.scrollTop !== previous) {
        following = view.scrollHeight - view.clientHeight - view.scrollTop < 64;
        previous = view.scrollTop;
      }
    }

    // Also follow layout changes from diagrams and the growing composer.
    const observer = new ResizeObserver(() => {
      if (following && !frame) frame = requestAnimationFrame(follow);
    });
    observer.observe(view);
    observer.observe(column.current!);
    view.addEventListener("scroll", onScroll);
    return () => {
      observer.disconnect();
      cancelAnimationFrame(frame);
      view.removeEventListener("scroll", onScroll);
    };
  }, []);

  return { list, column };
}

function ChatApp() {
  const [draft, setDraft] = useState("");
  const input = useRef<HTMLTextAreaElement>(null);
  const { list, column } = useTranscriptScroll();
  const history = messages.value;
  const latest = history.at(-1);
  const streaming = busy.value && latest?.role === "assistant";
  const ready = !busy.value && !!draft.trim();

  useEffect(() => {
    startChat().catch((err) => console.error("md-chat init failed:", err));
  }, []);

  useLayoutEffect(() => {
    const field = input.current!;
    const resize = () => {
      field.style.height = "auto";
      field.style.height = `${field.scrollHeight}px`;
    };
    resize();
    window.addEventListener("resize", resize);
    return () => window.removeEventListener("resize", resize);
  }, [draft]);

  function submit(text: string) {
    if (!text.trim() || busy.value) return;
    setDraft("");
    input.current?.focus();
    void sendPrompt(text);
  }

  return (
    <DesktopTheme layout="column">
      <TitleBar start={<Sparkles size={15} />} title="md-chat" />
      <main class={cx(styles.root, behind)}>
        {!history.length && !busy.value && (
          <Backdrop opacity={0.6}><GhostFibers glowColor="#6d7fd6" /></Backdrop>
        )}
        <div class={styles.list} ref={list}>
          <div class={styles.column} ref={column}>
            {!history.length && !busy.value && (
              <section class={styles.empty}>
                <Sparkles size={32} strokeWidth={1.5} />
                <h1>What’s on your mind?</h1>
                <div class={styles.starters}>
                  {starters.map((prompt) => (
                    <button key={prompt} onClick={() => submit(prompt)}>{prompt}</button>
                  ))}
                </div>
              </section>
            )}
            {history.map((msg) => (
              <Message key={msg.id} msg={msg} streaming={streaming && msg === latest} />
            ))}
            {busy.value && !streaming && (
              <div role="status" class={styles.thinking}><WaitingText>Thinking…</WaitingText></div>
            )}
          </div>
        </div>
        <form class={styles.dock} onSubmit={(event) => {
          event.preventDefault();
          submit(draft);
        }}>
          <div class={styles.composer}>
            <textarea
              ref={input}
              rows={1}
              autoFocus
              aria-label="Message"
              placeholder="Message…"
              value={draft}
              onInput={(event) => setDraft(event.currentTarget.value)}
              onKeyDown={(event) => {
                if (event.key === "Enter" && !event.shiftKey && !event.isComposing) {
                  event.preventDefault();
                  submit(draft);
                }
              }}
            />
            <button type="submit" aria-label="Send" title="Send" disabled={!ready}>
              <ArrowUp size={18} strokeWidth={2.5} />
            </button>
          </div>
          <div class={styles.caption}>
            <span title={providerName.value}>{providerName.value}</span>
            Enter to send · Shift+Enter for newline
          </div>
        </form>
      </main>
    </DesktopTheme>
  );
}

render(<ChatApp />, document.getElementById("app")!);
