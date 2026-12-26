# md-launch: an AI mode, a shared files capability, and previews

## Where this comes from

Three requests on top of the finished bar fix (`bar/src/common.ts`, `ui/bar/icons.tsx` — plug icon
alongside the battery icon, bar reloaded):

1. **A mode for prompts nothing else matches** — plain questions go to a model (Nemotron / NVIDIA
   first), and **Enter opens a chat interface** showing full-body answers: text, code, images,
   diagrams, animation. Both apps use the shared NVIDIA NIM client.
2. **File search inside md-launch, with a real preview** — at minimum video, images, code with
   syntax highlighting, PDFs, and docx/xlsx/pptx.
3. **That file search must be shared with `md-diskspace`**: make the file machinery its own
   *capability*, so both apps reuse one implementation.

The rules of the codebase apply throughout: a mode is one file in `launch/src/modes/`, reaches the
system only through typed host functions or capabilities, and every visual thing lives in the
shared `ui/` packages.

---

## The shape of the repo, and why it decides the design

```
minidesktop/            (repo: minidesktop)
├── aerogel/            (submodule → aerogel.git)          ← the only repo both sides can reach
│   ├── diskspace/      (submodule → diskspace.git)
│   ├── gsnode/         (submodule → gsnode.git)
│   ├── ui/             (@aerogel/ui — shared Preact components)
│   └── src-zig/        (the host runtime)
├── launch/  bar/  dialog/  pdf/  image-viewer/  font/  …
```

Consequences, verified in the code:

- **Only the aerogel repo is reachable from both sides.** `minidesktop/launch` already depends on
  it as a Zig package (`launch/build.zig.zon`: `.aerogel = .{ .path = "../aerogel" }`).
  `aerogel/diskspace` sits *inside* it, so it can reach `aerogel/` as `..`.
- **A capability is a Zig concept.** `aerogel.Capability` (`aerogel/src-zig/capability.zig`) is
  started by `App.init(.{ .capabilities = … })` — only reachable by a **program that links aerogel
  as a library**. `md-launch` and `md-bar` are such programs; `md-diskspace` today is **not**: it
  runs the generic CLI host (`aerogel --config ./aerogel.cfg.json`) with a **C** native library
  (`aerogel/diskspace/native/*.c`) loaded through `loadLibrary`.
- **So `md-diskspace` needs a thin Zig host** to host a capability. Its C scanner stays exactly as
  it is (budget-aware, multi-threaded, good code); the *file search* moves to the shared capability.
- **Bytes come from aerogel's built-in FS**, not from an app route: `fs_open` returns a grant
  token, the page reads it with `fetch(window.aerogel.fileUrl(token))` **including `Range`
  requests** (`aerogel/docs/builtin_fs.md`). Works standalone *and* in the shared daemon, so
  images, video (seeking) and PDF bytes work the same in both apps.

### Decisions

| Decision | Choice | Why |
|---|---|---|
| Where the shared code lives | `aerogel/src-zig/files/` in the **aerogel** repo, exposed as the `files` module of the aerogel package | The only place both repos can reach; aerogel already exports a second module (`wayland`) the same way |
| The capability's name | `files` — commands `files.search`, `files.preview`, `files.open`; channels `files.results`, `files.preview`, `files.index` | One name, one contract, both apps call the same thing |
| The search index | Built lazily in the background (worker thread) per app; `fd`/`fdfind` when it is on `PATH`, a Zig walk otherwise | md-launch must paint in ~95 ms; an index cannot be built up front |
| Preview bytes | aerogel `builtinFs` (`fs_open` + `fileUrl(token)`), enabled in both apps' configs | One mechanism, `Range` support, no per-app file routes, works in the daemon |
| Text/code/office previews | Extracted **in the capability** (native Zig) | Big files, ZIP parsing and mime knowledge belong in the host, not in the page |
| Where the AI answer is shown | A new tool `chat/` (`md-chat`), opened by the launcher | md-launch exits right after an action; a chat window with follow-ups and rich rendering is a separate app |
| Does the launcher call the model? | **No.** The AI row is just "Ask Nemotron: &lt;question&gt;" | No API call per keystroke, no key in the launcher |
| How the AI row is triggered | `prefix: "@ai "` (the same `prefix` field math uses for `=`), plus automatically when nothing else matched | Reuses the existing prefix mechanism; bangs keep `!` |
| "Nothing else matched" | New `fallback?: boolean` on `Mode`; the router hides fallback rows when another mode scored ≥ `score.match(0.5)` | `claim` cannot know what other modes found, so the gate belongs in the router |
| Where the model runs | NVIDIA NIM | Both apps stream answers through `chat/src/provider.zig` |
| Shared TS client and preview UI | `@aerogel/ui` gains `./files` (types + client) and `./preview` (the preview pane) | Both apps depend on `@aerogel/ui` already; one shared component set, per the project's sharing principle |

---

## Phase 1 — The shared files capability (in the aerogel repo)

Lives in `aerogel/src-zig/files/`, exported from `aerogel/build.zig` as two modules — `files`
(the pure core) and `files_capability` (the aerogel adapter) — so both apps get the same types.

### 1.1 `aerogel/src-zig/files/core.zig` — the shared core (std only, no aerogel)

- `pub const Kind = enum { text, code, image, video, pdf, office, archive, binary }`
- `pub fn classify(path: []const u8) Kind` — by extension, with a table that also yields the MIME
  type and the highlighter language.
- `pub fn languageOf(path) ?[]const u8` — extension → highlight.js language.
- `pub fn search(allocator, index, query, limit) []Match` — over the index, ranked by
  basename match then path depth (the page re-ranks with `fuzzysort`, which md-launch already has).
- `pub fn buildIndex(allocator, io, roots) !Index` — the walk: `XDG_DOCUMENTS_DIR`,
  `XDG_DOWNLOAD_DIR`, `XDG_PICTURES_DIR`, `XDG_VIDEOS_DIR`, `XDG_MUSIC_DIR`, `$HOME` (depth-limited,
  skipping `.*`, `node_modules`, `.git`); `fd`/`fdfind` when it is on `PATH` is the fast path.
- `pub fn preview(allocator, io, path, kind) Preview` — text/code head (≤ 256 KB), office text and
  embedded media, archive entry list, hexdump for binary.
- `pub fn readZip(allocator, io, path) !Archive` — central directory + `std.compress.flate`;
  gives docx/xlsx/pptx text (`word/document.xml`, `xl/sharedStrings.xml` + `xl/worksheets/*.xml`,
  `ppt/slides/slideN.xml`) and the media inside (`word/media/*`, `ppt/media/*`), and archive listings.
  No external `unzip` needed.

### 1.2 `aerogel/src-zig/files/capability.zig` — the aerogel adapter

```zig
pub const Files = struct {
    host: aerogel.CapabilityHost = undefined,
    index: ?Index = null,

    pub const Command = union(enum) {
        search: struct { query: []const u8, limit: u32 = 50 },
        preview: struct { path: []const u8 },
        open: struct { path: []const u8 },
    };

    pub fn start(self: *Files, host: aerogel.CapabilityHost) !void {
        self.host = host;
        // The index is built in the background, on the worker's thread.
        const worker = try host.loop.worker();
        try worker.post(self, buildIndex);
    }

    pub fn run(self: *Files, command: Command) !void {
        switch (command) {
            .search => |s| self.host.publish("results", .{ .generation = self.next(), .matches = … }),
            .preview => |p| self.host.publish("preview", .{ .path = p.path, .preview = … }),
            .open => |o| spawnViewer(o.path),   // md-pdf / md-image-viewer / md-font / xdg-open
        }
    }
};
```

- `run` runs on the app's loop, so it must not wait: the index build and the preview extraction go
  to `host.loop.worker()`; `run` only publishes.
- **Channels are latest-value**, so every payload carries a `generation` counter and the page
  ignores stale ones.
- `open` uses `aerogel.utils.spawnDetached` (the same helper md-launch uses for `xdg-open`).

### 1.3 `aerogel/build.zig`

```zig
const files = b.addModule("files", .{ .root_source_file = b.path("src-zig/files/core.zig"), … });
const files_capability = b.addModule("files_capability", .{ .root_source_file = b.path("src-zig/files/capability.zig"), … });
files_capability.addImport("aerogel", aerogel_module);
```

Both apps then do `exe.root_module.addImport("files", dep.module("files"))` and
`addImport("files_capability", dep.module("files_capability"))`.

### 1.4 Shared TS: `@aerogel/ui`

- `aerogel/ui/src/files.ts` (new export `"./files"`): the `SearchResult`, `Preview`, `PreviewKind`
  types and a small client — `searchFiles(query)`, `previewFile(path)`, `openFile(path)` — that
  calls `aerogel.call("files.search", …)` and friends. One implementation, both apps.
- `aerogel/ui/src/preview/` (new export `"./preview"`): `PreviewPane.tsx` + `preview.module.css`,
  rendering by kind — text/code (highlight.js, injected by the app so the shared package does not
  depend on it), image, video, archive/binary, and a `renderers.pdf` prop for the app's own PDF
  renderer. CSS transitions for the swap between kinds, with `prefers-reduced-motion` honoured
  (the `ui/bar/panels/Popout.module.css` pattern).

### 1.5 Tests

- `aerogel/tests/files.zig`: kind classification per extension, ZIP central-directory parsing, and
  docx/xlsx/pptx text extraction from a small archive built in the test.

---

## Phase 2 — md-launch uses the capability (minidesktop repo)

### 2.1 `launch/src/main.zig`

- `.capabilities = &.{ .init("files", &files_cap.Files{}) }` next to the app's own config.
- `.permissions.functions` is currently `&.{}` — an empty allow-list, which denies **everything**,
  capability calls included. It must name:
  `"files.search"`, `"files.preview"`, `"files.open"`, and the built-ins `"fs_roots"`, `"fs_stat"`,
  `"fs_open"`, `"fs_revoke"`.
- `.config.builtinFs = .{ .roots = &.{.{ .path = "/", .access = .read }} }` so the page can read
  file bytes (images, video, PDF) through grants.
- `launch/build.zig` imports the two new modules; `launch/build.zig.zon` already depends on aerogel.

### 2.2 `launch/src/modes/files.ts` (new mode)

- Claims input that looks like a file: contains `/`, starts with `~`, or ends in an extension
  (`/\.[a-z0-9]{1,5}$/i`); plus an explicit `prefix: "@file "` for a name-only search.
- `results()` calls `files.search` and ranks with `fuzzysort` (already a dependency) on the
  basename; rows score `score.match(quality)` so a good path match outranks the web fallback.
- The preview follows the selected row: the page calls `files.preview` and renders it with
  `PreviewPane` from `@aerogel/ui/preview`; binary kinds open a grant with `fs_open` and read the
  bytes with `fileUrl(token)` (Range requests, so video seeks).
- `launch/package.json` gains `highlight.js`; pdf.js stays vendored per app
  (`pdf/vendor/pdfjs`, v6.5.438) and is passed to `PreviewPane` as the `renderers.pdf` prop, so the
  shared package stays light.
- `launch/src/main.zig`'s CSP gains `script-src 'self' 'wasm-unsafe-eval'` and
  `worker-src 'self' blob:` for the pdf.js worker.

### 2.3 The preview pane in the launcher UI (`ui/launch/`)

- `ui/launch/launch.tsx`: two-column layout — results left, preview right; the preview follows the
  selected row (hover or arrow keys). The window grows from 640×440 to about 1080×640
  (`.widget` options in `launch/src/main.zig`); the preview column only takes space when a file row
  is selected.
- The pane itself is the shared `PreviewPane`; `ui/launch/` only wires it.

### 2.4 Tests

- `launch/tests/modes.test.ts`: the files mode claims paths and extensions, leaves a plain word
  alone, and ranks results.
- `launch/tests/router.test.ts`: the fallback gate (below).

---

## Phase 3 — md-diskspace uses the same capability (aerogel/diskspace repo)

### 3.1 A thin Zig host

- New `aerogel/diskspace/src/main.zig` + `build.zig` + `build.zig.zon`
  (`.aerogel = .{ .path = ".." }`, `.files` from the aerogel package): `App.init(init, .{
  .config_path = "aerogel.cfg.json", .capabilities = &.{ .init("files", &files_cap.Files{}) } })`,
  then the same window call `md-launch` uses (`runDesktopWindow`).
- `aerogel/diskspace/Makefile`: build the Zig host next to the existing C native library
  (`build-native`); `run` starts the new binary instead of `../zig-out/bin/aerogel --config …`.
- The **C scanner is untouched**: `aerogel.cfg.json` keeps `"loadLibrary": ["./native/libnative.so"]`,
  so `start_scan`, `get_tree_node`, `reveal_in_file_manager` and friends keep working through the
  existing generated `src/aerogel-types.ts`.
- `aerogel.cfg.json` gains `"builtinFs": { "roots": [{ "path": "/", "access": "read" }] }` and the
  `fs_*` names in `permissions.functions` (built-ins are denied unless named).

### 3.2 The page

- `aerogel/diskspace/src/components/SearchBar.tsx` today filters **only the open folder**
  (`entries.filter(…)`, `MAX_RESULTS = 10`). It gains the shared search on top: the same
  `@aerogel/ui/files` client, the same `PreviewPane`, so a hit found anywhere on disk previews the
  same way it does in md-launch.
- `aerogel/diskspace/src/lib/fileKinds.ts` (its own file→kind classification) is replaced by the
  shared `classify` — one table, one place to fix it.

---

## Phase 4 — The AI mode and the chat window (minidesktop repo)

### 4.1 The fallback gate and the AI row

- `launch/src/mode.ts`: add `fallback?: boolean` ("shown only when nothing else matched") and
  `export const matched = 1.5;` — the score at which a row counts as a real match
  (`score.match(0.5)`; apps' fuzzy quality already uses 0.5 as its floor).
- `launch/src/router.ts`: keep each mode's items per mode; the shown list is the items of every
  non-fallback mode **plus** the items of fallback modes *only if* no non-fallback mode produced a
  row with `score >= matched`. Re-evaluated whenever a late result arrives, since apps/math can
  answer after the AI row would first appear.
- `launch/src/modes/ai.ts` (new):

```ts
export const ai = defineMode({
  id: "ai",
  name: "Ask the model",
  icon: modeIcons.ai,
  prefix: "@ai ",
  fallback: true,
  needs: ["chat.open"],
  claim: (input) => (input.trim() ? { query: input.trim() } : null),
  results: (query, { host }) => [
    {
      id: "ask",
      title: `Ask Nemotron: “${query}”`,
      subtitle: "opens a chat window",
      score: score.fallback,
      actions: [{ label: "Ask", run: () => host("chat.open", { prompt: query }) }],
    },
  ],
});
```

- `launch/src/host.ts` + `host.zig`: add `"chat.open": (args: { prompt: string }) => void`, which
  does `spawnDetached("md-chat", "--prompt", prompt)`; a missing `md-chat` surfaces as an error in
  the launcher's footer.
- `launch/src/modes/index.ts`: `[bangs, math, apps, ai, web]` — `ai` **before** `web`, so the AI
  row is first when both show (the sort is stable; list order decides ties).
- `ui/launch/ModeIcons.tsx`: add `ai: <Sparkles />`.

### 4.2 `md-chat`, the chat window

New tool `chat/`, modelled on `dialog/` (a Zig app that embeds its own page):

```
chat/build.zig, build.zig.zon, Makefile, package.json, vite.config.ts, index.html, tsconfig.json
chat/src/main.zig        # CLI: --prompt <text> | --handoff <file>
chat/src/chat.zig        # aerogel.App.init, middleware, embedded assets, manages history, streams events
chat/src/provider.zig    # shared NVIDIA NIM client
chat/src/app.ts          # page bootstrap: state, event listeners
ui/chat/App.tsx, Message.tsx, chat.module.css
```

Registered in the root `Makefile` (`TOOLS`), `install.sh`, and the root `package.json`
(`workspaces`, `build`, `typecheck`); `VISION.md` gets a row.

**NVIDIA NIM** (`chat/src/provider.zig`)

Both hosts load `~/.config/md-chat/provider.json` and use the same streaming chat completions client.
The default model is `nvidia/nemotron-3.5-lightning-30b-a3b`. Supply `api_key` in the owner-only
configuration file or set `NVIDIA_API_KEY`. Only the host reads credentials. The launcher sends
its inline prompt and passes the question and answer to md-chat on Alt+Enter. Each chat window
keeps its conversation in memory and sends previous turns with follow-ups.

**Rich rendering** (`ui/chat/`): markdown via `marked` + **DOMPurify** (the repo has no sanitizer
today and no `dangerouslySetInnerHTML` precedent, so both are added deliberately), code blocks via
`highlight.js` (regex based, no `eval`), images from markdown URLs, animation via CSS
transitions/keyframes plus native animated SVG/GIF/video. Mermaid (diagrams) and KaTeX (math) are
follow-ups in the same `Message.tsx` slot — Mermaid needs a vendored bundle and `frame-src` for a
sandboxed iframe, à la `ui/pdf/App.tsx`.

**The window**: a normal window (~900×700), `TitleBar` from `@aerogel/ui`, message list, input at
the bottom, Enter sends. `--prompt` sends the first message.

---

## Order of work, and which repo each step lands in

| # | Step | Repo |
|---|---|---|
| 1 | `aerogel/src-zig/files/` (core + capability), `aerogel/build.zig` exports, `aerogel/tests/files.zig` | **aerogel** |
| 2 | `@aerogel/ui`: `./files` types+client, `./preview` pane | **aerogel** |
| 3 | md-launch: capability wiring, `files` mode, preview pane, `builtinFs`, CSP | **minidesktop** |
| 4 | md-diskspace: Zig host, config (`builtinFs`, permissions), SearchBar + PreviewPane | **diskspace** |
| 5 | Router fallback gate + `ai` mode + `chat.open` | **minidesktop** |
| 6 | `chat/` tool: conversation history, markdown/code rendering | **minidesktop** |
| 7 | Shared streaming client (NVIDIA NIM) | **minidesktop** |
| 8 | Mermaid + KaTeX in the chat | **minidesktop** |

The aerogel repo is a git submodule of minidesktop, and diskspace is a submodule of aerogel: each
step is a commit in its own repository, and the aerogel step has to land before the two that use it.

---

## Verification

- `make -C aerogel test` (or `zig build test` in `aerogel/`) — the new `files` unit tests.
- `make -C launch test` — Zig unit tests + `bun test tests` (router gate, mode routing).
- `make -C launch install && make -C chat install`, then:
  - `md-launch`, type `what is a monad` → the AI row appears (no app matched), Enter opens the
    chat window with an answer; `@ai …` forces it even when an app matches.
  - `md-launch`, type `report.pdf` → the file row appears, the preview shows the PDF;
    `notes.py` shows highlighted code; `clip.mp4` plays and seeks; `sheet.xlsx` shows its cells;
    `deck.pptx` shows slide text.
  - Typing an app name must not offer the AI row.
  - `md-diskspace` → Ctrl+F finds a file outside the open folder and previews it the same way.
- `make -C launch reload` / `make -C chat reload` restart the tools after a change.

## Risks and things to watch

- **The fallback gate is a routing change**: it touches every mode. The existing
  `launch/tests/modes.test.ts` expectations must keep passing; the new gate is tested beside them.
- **`permissions.functions` is an allow-list**: md-launch sets it to `&.{}`, which denies
  capability calls too. Every name has to be listed, and the built-in `fs_*` names are never
  implied.
- **Capabilities only exist in-process.** `Options.capabilities` is wired by `App.init`, so an app
  launched by the shared daemon (`aerogel launch`) has no capability functions at all — only native
  libraries and `fs_*`. md-launch (in-process, `runDesktopWindow`) and the new diskspace host
  (standalone) are fine; a future daemon-hosted md-diskspace would need the daemon to host
  capabilities.
- **pdf.js in the launcher** grows the embedded assets (`launch/build.zig` embeds `dist/*.js`); the
  pdf.js files are vendored on disk rather than inlined into `app.js`.
- **`fd` may not be installed**: the Zig walk is the fallback, slower on a big home directory —
  hence the worker thread and the result cap.
- **Office formats**: the preview is text + embedded images, not a layout-accurate render.
  Rendering those faithfully would mean LibreOffice; that is a separate decision.
