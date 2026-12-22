// md-dialog's page: one Preact component per dialog mode. The host serves the spec and takes the
// result over /_md/* (see web_frontend.zig); progress updates arrive over the aerogel bridge, and
// the file chooser browses with aerogel's built-in fs_* functions.

import { Button, TitleBar, html, render, useEffect, useLayoutEffect, useRef, useState } from "./ui/index.js";

const tokenMeta = document.querySelector('meta[name="md-dialog-token"]');
const rpcToken = tokenMeta?.getAttribute("content") || "";
tokenMeta?.remove();

const app = {
  spec: null,
  error: "",
  progress: { percent: 0, text: null, pulsate: false, done: false },
};
let settled = false;
// Enter calls this; each dialog sets it while it is shown.
let submit = null;

function clearPasswords() {
  for (const input of document.querySelectorAll("input[data-secret]")) input.value = "";
}

async function rpc(path, body) {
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

/** Call one of aerogel's built-in filesystem functions (aerogel/docs/builtin_fs.md). */
async function fsCall(name, request = {}) {
  const reply = await window.aerogel.callFn(name, new TextEncoder().encode(JSON.stringify(request)));
  return JSON.parse(new TextDecoder().decode(reply));
}

async function finish(path, body) {
  if (settled) return;
  settled = true;
  clearPasswords();
  try {
    await rpc(path, body);
  } catch {}
  window.close();
}

// Values are read before clearPasswords() runs: the body is built by the caller.
const finishOk = (values = []) => finish("/_md/submit", { values });
const cancel = () => finish("/_md/cancel", {});

const stripMnemonic = (s) => (s || "").replace(/_/g, "");

function Buttons({ children }) {
  return html`<div id="buttons" class="buttons">${children}</div>`;
}

function CancelButton({ label = "Cancel" }) {
  return html`<${Button} onClick=${cancel}>${label}<//>`;
}

/** An input whose initial value is set once, so re-rendering never overwrites what was typed. */
function Field({ initial = "", secret, focus, ...props }) {
  const ref = useRef(null);
  useLayoutEffect(() => {
    ref.current.value = initial;
    if (focus) ref.current.focus();
  }, []);
  return html`<input ref=${ref} type=${secret ? "password" : "text"} data-secret=${secret ? "" : undefined} autocomplete="off" ...${props} />`;
}

function Message({ spec }) {
  const kind = spec.mode === "warning" ? "warn" : spec.mode === "error" ? "error" : "";
  const glyph = { warning: "!", error: "×", question: "?" }[spec.mode] || "i";
  submit = () => finishOk();
  return html`
    <div id="main">
      <div class="msg-row">
        <div class=${`icon ${kind}`}>${glyph}</div>
        <p class="msg-text">${spec.text || ""}</p>
      </div>
    </div>
    <${Buttons}>
      ${spec.mode === "question"
        ? html`<${CancelButton} label=${stripMnemonic(spec.cancel_label || "No")} />
            <${Button} variant="primary" onClick=${submit}>${stripMnemonic(spec.ok_label || "Yes")}<//>`
        : html`<${Button} variant="primary" onClick=${submit}>OK<//>`}
    <//>`;
}

function Entry({ spec }) {
  const isPassword = spec.mode === "password";
  const label = spec.text ?? (isPassword ? "Type your password" : "");
  const main = useRef(null);
  submit = () => finishOk([main.current.querySelector("input").value]);
  return html`
    <div id="main" ref=${main}>
      ${label && html`<p class="label">${label}</p>`}
      <${Field} secret=${isPassword || spec.hide_text} initial=${isPassword ? "" : spec.entry_text || ""} focus />
    </div>
    <${Buttons}><${CancelButton} /><${Button} variant="primary" onClick=${() => submit()}>OK<//><//>`;
}

function Progress({ spec }) {
  const { percent, text, pulsate, done } = app.progress;
  submit = done ? () => finishOk() : null;
  return html`
    <div id="main">
      <p class="label">${text ?? (spec.text || "Running...")}</p>
      <div class=${pulsate ? "progress-track pulsate" : "progress-track"}>
        <div class="progress-fill" style=${{ width: `${Math.max(0, Math.min(100, percent))}%` }}></div>
      </div>
    </div>
    <${Buttons}>
      ${!spec.no_cancel && html`<${CancelButton} />`}
      <${Button} variant="primary" disabled=${!done} onClick=${() => submit?.()}>OK<//>
    <//>`;
}

function Forms({ spec }) {
  const main = useRef(null);
  submit = () => finishOk([...main.current.querySelectorAll(".form-grid :is(input, select)")].map((c) => c.value));
  return html`
    <div id="main" ref=${main}>
      ${spec.text && html`<p class="label">${spec.text}</p>`}
      <div class="form-grid">
        ${(spec.form_fields || []).map((field, i) => html`
          <label for=${`f_${i}`}>${field.label}</label>
          ${field.kind === "combo"
            ? html`<select id=${`f_${i}`}>${(field.combo_values || []).map((v) => html`<option value=${v}>${v}</option>`)}</select>`
            : html`<${Field} id=${`f_${i}`} secret=${field.kind === "password"} focus=${i === 0} />`}`)}
      </div>
    </div>
    <${Buttons}><${CancelButton} /><${Button} variant="primary" onClick=${() => submit()}>OK<//><//>`;
}

function formatSize(bytes) {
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

function joinPath(dir, name) {
  if (!dir) return name;
  if (dir.endsWith("/") || dir.endsWith("\\")) return dir + name;
  return dir + (dir.includes("\\") ? "\\" : "/") + name;
}

function splitPath(p) {
  const idx = Math.max(p.lastIndexOf("/"), p.lastIndexOf("\\"));
  if (idx < 0) return { dir: "", base: p };
  if (idx === p.length - 1) return { dir: p, base: "" };
  return { dir: idx === 0 ? "/" : p.slice(0, idx), base: p.slice(idx + 1) };
}

/** Drop ".", ".." and repeated slashes; the fs_* functions refuse "..". */
function normalizePath(p) {
  const parts = [];
  for (const part of p.split("/")) {
    if (part === "..") parts.pop();
    else if (part && part !== ".") parts.push(part);
  }
  return `/${parts.join("/")}`;
}

/** Folders first, then by name, ignoring case. */
const byKindThenName = (a, b) =>
  (b.kind === "directory") - (a.kind === "directory") || a.name.toLowerCase().localeCompare(b.name.toLowerCase());

function FileSelection({ spec }) {
  const [dir, setDir] = useState({ path: "", parent: null, entries: [] });
  const [pathText, setPathText] = useState("");
  const [selected, setSelected] = useState(() => new Set());
  const [filter, setFilter] = useState("");
  const [showHidden, setShowHidden] = useState(false);
  const [saveName, setSaveName] = useState("");
  const [prompt, setPrompt] = useState(null); // { overwrite: target } or { mkdir: true }
  const [error, setError] = useState("");
  const anchor = useRef(-1);
  const home = useRef("/");

  async function navigate(target, hidden = showHidden) {
    setError("");
    setPrompt(null);
    try {
      const path = normalizePath(target.startsWith("/") ? target : joinPath(dir.path || home.current, target));
      const { entries } = await fsCall("fs_list", { path });
      const shown = entries.filter((e) => hidden || !e.name.startsWith(".")).sort(byKindThenName);
      setDir({ path, parent: path === "/" ? null : splitPath(path).dir, entries: shown });
      setPathText(path);
      setSelected(new Set());
      anchor.current = -1;
    } catch (e) {
      setError(e.message);
    }
  }

  const goHome = () => navigate(home.current);

  // The starting folder, and the file name to save as.
  useEffect(() => {
    (async () => {
      let start = "";
      try {
        home.current = (await fsCall("fs_roots")).home || "/";
      } catch (e) {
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
      if (start) navigate(start);
      else goHome();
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
        } catch (e) {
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
  submit = null; // Enter is handled by the path and name fields here.

  function click(ev, entry, idx) {
    const full = joinPath(dir.path, entry.name);
    const many = spec.multiple && !spec.save;
    let next;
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

  function open(entry) {
    const full = joinPath(dir.path, entry.name);
    if (entry.kind === "directory") navigate(full);
    else if (!spec.directory) accept(new Set([full]), entry.name);
  }

  async function createFolder(input) {
    const name = input.value.trim();
    if (!name) return;
    try {
      await fsCall("fs_mkdir", { path: joinPath(dir.path, name) });
      await navigate(dir.path);
    } catch (e) {
      setError(e.message);
    }
  }

  function mkdirKey(e) {
    if (e.key !== "Enter" && e.key !== "Escape") return;
    e.preventDefault();
    e.stopPropagation();
    if (e.key === "Enter") createFolder(e.target);
    else setPrompt(null);
  }

  return html`
    <div id="main">
      <div class="fb-toolbar">
        <${Button} onClick=${() => dir.parent && navigate(dir.parent)}>Up<//>
        <${Button} onClick=${goHome}>Home<//>
        <input type="text" placeholder="Path" value=${pathText} onInput=${(e) => setPathText(e.target.value)}
          onKeyDown=${(e) => e.key === "Enter" && navigate(e.target.value.trim())} />
        <${Button} onClick=${() => navigate(pathText.trim())}>Go<//>
      </div>
      <div class="fb-subbar">
        <input type="text" placeholder="Filter..." value=${filter} onInput=${(e) => setFilter(e.target.value)} />
        <label><input type="checkbox" checked=${showHidden}
          onChange=${(e) => { setShowHidden(e.target.checked); navigate(dir.path, e.target.checked); }} />Show hidden</label>
        ${spec.save && html`<${Button} onClick=${() => setPrompt({ mkdir: true })}>New folder<//>`}
      </div>
      <div class="fb-list">
        ${visible.map((entry, idx) => {
          const isDir = entry.kind === "directory";
          return html`<div key=${entry.name} class=${selected.has(joinPath(dir.path, entry.name)) ? "fb-row selected" : "fb-row"}
            onClick=${(ev) => click(ev, entry, idx)} onDblClick=${() => open(entry)}>
            <span>${isDir ? "▸" : ""}</span>
            <span class="fb-name">${entry.name}</span>
            <span class="fb-size">${isDir ? "" : formatSize(entry.size)}</span>
          </div>`;
        })}
      </div>
      ${spec.save && html`<div class="fb-save-row">
        <label>Name:</label>
        <input type="text" placeholder="File name" value=${saveName}
          onInput=${(e) => { setSaveName(e.target.value); setPrompt(null); }}
          onKeyDown=${(e) => e.key === "Enter" && accept()} />
      </div>`}
      <div>
        ${prompt?.overwrite && html`<div class="confirm-bar">
          <span>"${prompt.name}" already exists. Overwrite?</span>
          <${Button} variant="primary" onClick=${() => finishOk([prompt.overwrite])}>Overwrite<//>
        </div>`}
        ${prompt?.mkdir && html`<div class="fb-save-row">
          <${Field} placeholder="New folder name" focus onKeyDown=${mkdirKey} />
          <${Button} variant="primary" onClick=${(e) => createFolder(e.target.previousElementSibling)}>Create<//>
          <${Button} onClick=${() => setPrompt(null)}>Cancel<//>
        </div>`}
      </div>
      <div class="fb-error">${error}</div>
    </div>
    <${Buttons}>
      <${CancelButton} />
      <${Button} variant="primary" disabled=${!canAccept} onClick=${() => accept()}>${spec.save ? "Save" : "Open"}<//>
    <//>`;
}

const DIALOGS = {
  info: Message,
  warning: Message,
  error: Message,
  question: Message,
  entry: Entry,
  password: Entry,
  progress: Progress,
  forms: Forms,
  file_selection: FileSelection,
};

function App() {
  const { spec, error } = app;
  const Dialog = spec && DIALOGS[spec.mode];
  return html`
    <${TitleBar} title=${spec?.title || "md-dialog"} onClose=${cancel} />
    <div id="content">
      ${error
        ? html`<div id="main">md-dialog error: ${error}</div>
            <${Buttons}><${Button} variant="primary" onClick=${cancel}>Close<//><//>`
        : Dialog && html`<${Dialog} spec=${spec} />`}
    </div>`;
}

function renderUI() {
  render(html`<${App} />`, document.getElementById("app"));
}

function applyWindowSize(spec) {
  const width = { file_selection: 680, forms: 440, progress: 400 }[spec.mode] || 380;
  const height =
    spec.mode === "file_selection" ? 520 :
    spec.mode === "forms" ? Math.min(580, 180 + (spec.form_fields || []).length * 46) :
    spec.mode === "entry" || spec.mode === "password" ? 215 :
    spec.mode === "progress" ? 195 : 205;
  window.resizeTo(spec.width > 0 ? spec.width : width, spec.height > 0 ? spec.height : height);
}

function onBridgeEvent(data) {
  let ev;
  try {
    ev = JSON.parse(new TextDecoder().decode(data));
  } catch {
    return;
  }
  const progress = app.progress;
  if (ev?.type === "percent") progress.percent = ev.value;
  else if (ev?.type === "text") progress.text = ev.value;
  else if (ev?.type === "eof") {
    progress.pulsate = false;
    if (!ev.auto_close) {
      progress.percent = 100;
      progress.done = true;
    }
  } else if (ev?.type === "finish" || ev?.type === "timeout" || ev?.type === "close") {
    settled = true;
    clearPasswords();
    window.close();
    return;
  } else return;
  renderUI();
}

window.addEventListener("pagehide", clearPasswords);
window.addEventListener("keydown", (e) => {
  if (e.key === "Escape") {
    e.preventDefault();
    cancel();
  } else if (e.key === "Enter" && submit && !["TEXTAREA", "BUTTON"].includes(e.target?.tagName)) {
    e.preventDefault();
    submit();
  }
});

async function boot() {
  window.aerogel?.onMessage?.("md-dialog", onBridgeEvent);
  const spec = await rpc("/_md/spec");
  Object.assign(app.progress, { percent: spec.percentage || 0, pulsate: Boolean(spec.pulsate) });
  app.spec = spec;
  document.title = spec.title || "md-dialog";
  applyWindowSize(spec);
  renderUI();
  if (spec.trace_startup) {
    requestAnimationFrame(() => rpc("/_md/trace", { event: "window_visible" }).catch(() => {}));
  }
}

renderUI();
boot().catch((e) => {
  app.error = e.message;
  renderUI();
});
