// md-dialog's page: one Preact component per dialog mode. md-dialog serves the spec and takes the
// result over /_md/* (see dialog.zig); progress updates arrive over the aerogel bridge, and the
// file chooser browses with aerogel's built-in fs_* functions.

import "@aerogel/ui/base.css";
import { Button, cx, Input, ProgressBar, Select, TitleBar } from "@aerogel/ui";
import { render } from "preact";
import { useEffect, useLayoutEffect, useRef, useState } from "preact/hooks";
import styles from "./dialog.module.css";

const rpcToken = new URLSearchParams(location.search).get("k") || "";

const app: {
  spec: any;
  error: string;
  progress: { percent: number; text: string | null; done: boolean };
} = {
  spec: null,
  error: "",
  progress: { percent: 0, text: null, done: false },
};
let settled = false;
let submit: (() => void) | null = null;

function clearPasswords() {
  for (const input of document.querySelectorAll<HTMLInputElement>("input[data-secret]")) input.value = "";
}

async function rpc(path: string, body?: unknown) {
  const res = await fetch(path, {
    method: body === undefined ? "GET" : "POST",
    headers: { "Content-Type": "application/json", "X-MD-Token": rpcToken },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  if (!res.ok) {
    const msg = await res.text().catch(() => "request failed");
    throw new Error(msg || `HTTP ${res.status}`);
  }
  return (res.headers.get("content-type") || "").includes("application/json") ? res.json() : null;
}

async function fsCall(name: string, request: Record<string, unknown> = {}) {
  const reply = await (window as any).aerogel.callFn(name, new TextEncoder().encode(JSON.stringify(request)));
  return JSON.parse(new TextDecoder().decode(reply));
}

async function finish(path: string, body: unknown) {
  if (settled) return;
  settled = true;
  clearPasswords();
  try {
    await rpc(path, body);
  } catch {}
  window.close();
}

const finishOk = (values: string[] = []) => finish("/_md/submit", { values });
const cancel = () => finish("/_md/cancel", {});
const stripMnemonic = (s: string) => s.replace(/_/g, "");

function Buttons({ children }: { children: any }) {
  return <div class={styles.buttons} data-testid="buttons">{children}</div>;
}

function CancelButton({ label = "Cancel" }: { label?: string }) {
  return <Button onClick={cancel}>{label}</Button>;
}

function Field({ initial = "", secret, focus, ...props }: any) {
  const ref = useRef<HTMLInputElement>(null);
  useLayoutEffect(() => {
    if (!ref.current) return;
    ref.current.value = initial;
    if (focus) ref.current.focus();
  }, []);
  return (
    <Input
      ref={ref}
      type={secret ? "password" : "text"}
      data-secret={secret ? "" : undefined}
      autoComplete="off"
      {...props}
    />
  );
}

function Message({ spec }: { spec: any }) {
  const kind = ({ warning: "warn", err: "error" } as Record<string, string>)[spec.mode] || "";
  const glyph = ({ warning: "!", err: "×", question: "?" } as Record<string, string>)[spec.mode] || "i";
  submit = () => finishOk();
  return (
    <>
      <div class={styles.main}>
        <div class={styles.messageRow}>
          <div class={cx(styles.icon, styles[kind])}>{glyph}</div>
          <p class={styles.messageText}>{spec.text || ""}</p>
        </div>
      </div>
      <Buttons>
        {spec.mode === "question" ? (
          <>
            <CancelButton label={stripMnemonic(spec.cancel_label || "No")} />
            <Button variant="primary" onClick={submit}>
              {stripMnemonic(spec.ok_label || "Yes")}
            </Button>
          </>
        ) : (
          <Button variant="primary" onClick={submit}>
            OK
          </Button>
        )}
      </Buttons>
    </>
  );
}

function Entry({ spec }: { spec: any }) {
  const isPassword = spec.mode === "password";
  const label = spec.text ?? (isPassword ? "Type your password" : "");
  const main = useRef<HTMLDivElement>(null);
  submit = () => finishOk([main.current!.querySelector("input")!.value]);
  return (
    <>
      <div class={styles.main} ref={main}>
        {label && <p class={styles.label}>{label}</p>}
        <Field secret={isPassword || spec.hide_text} initial={isPassword ? "" : spec.entry_text || ""} focus />
      </div>
      <Buttons>
        <CancelButton />
        <Button variant="primary" onClick={() => submit?.()}>
          OK
        </Button>
      </Buttons>
    </>
  );
}

function Progress({ spec }: { spec: any }) {
  const { percent, text, done } = app.progress;
  const pulsate = spec.pulsate && !done;
  submit = done ? () => finishOk() : null;
  return (
    <>
      <div class={styles.main}>
        <p class={styles.label} data-testid="progress-text">{text ?? (spec.text || "Running...")}</p>
        <ProgressBar value={percent} pulsate={Boolean(pulsate)} />
      </div>
      <Buttons>
        {!spec.no_cancel && <CancelButton />}
        <Button variant="primary" disabled={!done} onClick={() => submit?.()}>
          OK
        </Button>
      </Buttons>
    </>
  );
}

function Forms({ spec }: { spec: any }) {
  const main = useRef<HTMLDivElement>(null);
  submit = () =>
    finishOk(
      [...main.current!.querySelectorAll<HTMLInputElement | HTMLSelectElement>("input, select")].map(
        (c) => c.value,
      ),
    );
  return (
    <>
      <div class={styles.main} ref={main}>
        {spec.text && <p class={styles.label}>{spec.text}</p>}
        <div class={styles.form} data-testid="form">
          {(spec.form_fields || []).map((field: any, i: number) => (
            <>
              <label for={`f_${i}`}>{field.label}</label>
              {field.kind === "combo" ? (
                <Select
                  id={`f_${i}`}
                  options={(field.combo_values || []).map((v: string) => ({ value: v, label: v }))}
                />
              ) : (
                <Field id={`f_${i}`} secret={field.kind === "password"} focus={i === 0} />
              )}
            </>
          ))}
        </div>
      </div>
      <Buttons>
        <CancelButton />
        <Button variant="primary" onClick={() => submit?.()}>
          OK
        </Button>
      </Buttons>
    </>
  );
}

function formatSize(bytes: number) {
  if (bytes < 1024) return `${bytes} B`;
  const units = ["KB", "MB", "GB", "TB"];
  let v = bytes / 1024;
  let i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return `${v.toFixed(v < 10 ? 1 : 0)} ${units[i]}`;
}

function joinPath(dir: string, name: string) {
  if (!dir) return name;
  if (dir.endsWith("/") || dir.endsWith("\\")) return dir + name;
  return dir + (dir.includes("\\") ? "\\" : "/") + name;
}

function splitPath(p: string) {
  const idx = Math.max(p.lastIndexOf("/"), p.lastIndexOf("\\"));
  if (idx < 0) return { dir: "", base: p };
  if (idx === p.length - 1) return { dir: p, base: "" };
  return { dir: idx === 0 ? "/" : p.slice(0, idx), base: p.slice(idx + 1) };
}

function normalizePath(p: string) {
  const parts: string[] = [];
  for (const part of p.split("/")) {
    if (part === "..") parts.pop();
    else if (part && part !== ".") parts.push(part);
  }
  return `/${parts.join("/")}`;
}

const byKindThenName = (a: any, b: any) =>
  Number(b.kind === "directory") - Number(a.kind === "directory") ||
  a.name.toLowerCase().localeCompare(b.name.toLowerCase());

function FileSelection({ spec }: { spec: any }) {
  const [dir, setDir] = useState<{ path: string; parent: string | null; entries: any[] }>({
    path: "",
    parent: null,
    entries: [],
  });
  const [pathText, setPathText] = useState("");
  const [selected, setSelected] = useState<Set<string>>(() => new Set());
  const [filter, setFilter] = useState("");
  const [showHidden, setShowHidden] = useState(false);
  const [saveName, setSaveName] = useState("");
  const [prompt, setPrompt] = useState<any>(null);
  const [error, setError] = useState("");
  const anchor = useRef(-1);
  const home = useRef("/");

  async function navigate(target: string, hidden = showHidden) {
    setError("");
    setPrompt(null);
    try {
      const path = normalizePath(target.startsWith("/") ? target : joinPath(dir.path || home.current, target));
      const { entries } = await fsCall("fs_list", { path });
      const shown = entries.filter((e: any) => hidden || !e.name.startsWith(".")).sort(byKindThenName);
      setDir({ path, parent: path === "/" ? null : splitPath(path).dir, entries: shown });
      setPathText(path);
      setSelected(new Set());
      anchor.current = -1;
    } catch (e: any) {
      setError(e.message);
    }
  }

  useEffect(() => {
    (async () => {
      let start = "";
      try {
        home.current = (await fsCall("fs_roots")).home || "/";
      } catch (e: any) {
        setError(e.message);
      }
      if (spec.filename) {
        try {
          const st = await fsCall("fs_stat", { path: spec.filename });
          if (st.exists && st.kind === "directory") {
            start = spec.filename;
          } else {
            const parts = splitPath(spec.filename);
            start = parts.dir;
            if (spec.save && parts.base) setSaveName(parts.base);
          }
        } catch {}
      }
      navigate(start || home.current);
    })();
  }, []);

  const query = filter.trim().toLowerCase();
  const visible = query ? dir.entries.filter((e) => e.name.toLowerCase().includes(query)) : dir.entries;
  const canAccept = spec.save ? saveName.trim().length > 0 : spec.directory || selected.size > 0;

  async function accept(chosen = selected, typed = saveName) {
    setError("");
    if (spec.save) {
      const name = typed.trim();
      if (!name) return;
      const target = normalizePath(name.startsWith("/") ? name : joinPath(dir.path, name));
      if (spec.confirm_overwrite && prompt?.overwrite !== target) {
        try {
          if ((await fsCall("fs_stat", { path: target })).exists) {
            setPrompt({ overwrite: target, name });
            return;
          }
        } catch (e: any) {
          setError(e.message);
          return;
        }
      }
      finishOk([target]);
      return;
    }
    let picked = [...chosen];
    if (spec.directory && picked.length === 0) picked = [dir.path];
    if (picked.length === 0) return;
    finishOk(spec.multiple ? picked : [picked[0]]);
  }
  submit = null;

  function click(ev: MouseEvent, entry: any, idx: number) {
    const full = joinPath(dir.path, entry.name);
    const many = spec.multiple && !spec.save;
    let next: Set<string>;
    if (ev.shiftKey && anchor.current >= 0 && many) {
      const [lo, hi] = [anchor.current, idx].sort((a, b) => a - b);
      next = new Set(visible.slice(lo, hi + 1).map((e) => joinPath(dir.path, e.name)));
    } else if ((ev.ctrlKey || ev.metaKey) && many) {
      next = new Set(selected);
      if (!next.delete(full)) next.add(full);
    } else {
      next = new Set([full]);
    }
    anchor.current = idx;
    setPrompt(null);
    setSelected(next);
    if (spec.save && entry.kind !== "directory") setSaveName(entry.name);
  }

  function open(entry: any) {
    const full = joinPath(dir.path, entry.name);
    if (entry.kind === "directory") navigate(full);
    else if (!spec.directory) accept(new Set([full]), entry.name);
  }

  async function createFolder(input: HTMLInputElement) {
    const name = input.value.trim();
    if (!name) return;
    try {
      await fsCall("fs_mkdir", { path: joinPath(dir.path, name) });
      await navigate(dir.path);
    } catch (e: any) {
      setError(e.message);
    }
  }

  function mkdirKey(e: KeyboardEvent) {
    if (e.key !== "Enter" && e.key !== "Escape") return;
    e.preventDefault();
    e.stopPropagation();
    if (e.key === "Enter") createFolder(e.target as HTMLInputElement);
    else setPrompt(null);
  }

  return (
    <>
      <div class={styles.main}>
        <div class={styles.toolbar}>
          <Button onClick={() => dir.parent && navigate(dir.parent)}>Up</Button>
          <Button onClick={() => navigate(home.current)}>Home</Button>
          <Input
            type="text"
            placeholder="Path"
            value={pathText}
            onInput={(e) => setPathText(e.currentTarget.value)}
            onKeyDown={(e) => e.key === "Enter" && navigate(e.currentTarget.value.trim())}
          />
          <Button onClick={() => navigate(pathText.trim())}>Go</Button>
        </div>
        <div class={styles.subbar}>
          <Input
            type="text"
            placeholder="Filter..."
            value={filter}
            onInput={(e) => setFilter(e.currentTarget.value)}
          />
          <label>
            <input
              type="checkbox"
              checked={showHidden}
              onChange={(e) => {
                setShowHidden(e.currentTarget.checked);
                navigate(dir.path, e.currentTarget.checked);
              }}
            />
            Show hidden
          </label>
          {spec.save && <Button onClick={() => setPrompt({ mkdir: true })}>New folder</Button>}
        </div>
        <div class={styles.list} data-testid="files">
          {visible.map((entry, idx) => {
            const isDir = entry.kind === "directory";
            return (
              <div
                key={entry.name}
                class={cx(styles.row, selected.has(joinPath(dir.path, entry.name)) && styles.selected)}
                data-testid="file"
                onClick={(ev) => click(ev, entry, idx)}
                onDblClick={() => open(entry)}
              >
                <span>{isDir ? "▸" : ""}</span>
                <span class={styles.name} data-testid="file-name">{entry.name}</span>
                <span class={styles.size}>{isDir ? "" : formatSize(entry.size)}</span>
              </div>
            );
          })}
        </div>
        {spec.save && (
          <div class={styles.saveRow}>
            <label>Name:</label>
            <Input
              type="text"
              placeholder="File name"
              value={saveName}
              onInput={(e) => {
                setSaveName(e.currentTarget.value);
                setPrompt(null);
              }}
              onKeyDown={(e) => e.key === "Enter" && accept()}
            />
          </div>
        )}
        <div>
          {prompt?.overwrite && (
            <div class={styles.confirm} data-testid="confirm">
              <span>"{prompt.name}" already exists. Overwrite?</span>
              <Button variant="primary" onClick={() => finishOk([prompt.overwrite])}>
                Overwrite
              </Button>
            </div>
          )}
          {prompt?.mkdir && (
            <div class={styles.saveRow}>
              <Field placeholder="New folder name" focus onKeyDown={mkdirKey} />
              <Button
                variant="primary"
                onClick={(e) => createFolder(e.currentTarget.previousElementSibling as HTMLInputElement)}
              >
                Create
              </Button>
              <Button onClick={() => setPrompt(null)}>Cancel</Button>
            </div>
          )}
        </div>
        <div class={styles.problem}>{error}</div>
      </div>
      <Buttons>
        <CancelButton />
        <Button variant="primary" disabled={!canAccept} onClick={() => accept()}>
          {spec.save ? "Save" : "Open"}
        </Button>
      </Buttons>
    </>
  );
}

const DIALOGS: Record<string, any> = {
  info: Message,
  warning: Message,
  err: Message,
  question: Message,
  entry: Entry,
  password: Entry,
  progress: Progress,
  forms: Forms,
  file_selection: FileSelection,
};

function App() {
  const { spec, error } = app;
  const DialogComp = spec && DIALOGS[spec.mode];
  return (
    <>
      <TitleBar title={spec?.title || "md-dialog"} onClose={cancel} />
      <div class={styles.content}>
        {error ? (
          <>
            <div class={styles.main}>md-dialog error: {error}</div>
            <Buttons>
              <Button variant="primary" onClick={cancel}>
                Close
              </Button>
            </Buttons>
          </>
        ) : (
          DialogComp && <DialogComp spec={spec} />
        )}
      </div>
    </>
  );
}

function renderUI() {
  render(<App />, document.getElementById("app")!);
}

function applyWindowSize(spec: any) {
  window.resizeTo(spec.width, spec.height);
}

function onProgress(data: ArrayBuffer) {
  app.progress = JSON.parse(new TextDecoder().decode(data));
  renderUI();
}

window.addEventListener("pagehide", clearPasswords);
window.addEventListener("keydown", (e) => {
  if (e.key === "Escape") {
    e.preventDefault();
    cancel();
  } else if (e.key === "Enter" && submit && (e.target as HTMLElement)?.tagName !== "BUTTON") {
    e.preventDefault();
    submit();
  }
});

async function boot() {
  (window as any).aerogel.onMessage("md-dialog", onProgress);
  await (window as any).aerogel.ready;
  const { spec, progress } = await rpc("/_md/spec");
  app.progress = progress;
  app.spec = spec;
  document.title = spec.title;
  applyWindowSize(spec);
  renderUI();
}

renderUI();
boot().catch((e) => {
  app.error = e.message;
  renderUI();
});
