# PLAN — md-launch: an AI mode, and file search with preview

Status: plan, not started. Two features on top of the finished bar fix
(`bar/src/common.ts`, `ui/bar/icons.tsx` — plug icon beside the battery icon, bar reloaded).

1. **An AI mode**: prompts that match nothing else go to a model (Nemotron / NVIDIA first), and
   **Enter opens a chat interface** with full-body answers — text, code, images, diagrams,
   animation. The provider must be swappable: **a CLI today (`cmd`), a web API later**.
2. **File search inside md-launch with a real preview** — video, images, code with syntax
   highlighting, PDFs, docx/xlsx/pptx — **shared with `md-diskspace`** as one capability.

---

## 1. What the code says (the facts the design rests on)

Verified in the tree, not assumed:

| Fact | Where |
|---|---|
| `aerogel/` is a submodule of `minidesktop`; `aerogel/diskspace` is a submodule of `aerogel` | `.gitmodules` at both levels |
| The **aerogel repo is the only place both sides can reach** | `launch/build.zig.zon`: `.aerogel = .{ .path = "../aerogel" }` |
| **One JSON-RPC envelope** (`{id, method, params}` / `{id, result}` / `{id, error}` / event `{method, params}`) is reused across 4 links: launchers↔daemon (`AF_UNIX SOCK_STREAM`), aerogel↔`md-layer-proxy` (`AF_UNIX SOCK_STREAM`, newline-delimited), page↔host (WS text frames), and daemon↔Chromium (CDP pipe) | `protocol/message.zig`, `daemon/protocol.zig`, `protocol/layer.zig`, `platform/linux/window.zig`, `protocol/cdp.zig` |
| **Binary wire protocol** runs on the same `/_aerogel/ws` socket in binary frames (`u32 token \| u16 id/status \| u16 flags`): used for native `.so` calls, `fs_save_as`, and `FlagMessage` (`0x1`) topics | `bridge/wire.zig`, `bridge/bridge.zig`, `docs/bridge.md` §2 |
| A **shared library capability** (`NativeCapability`) loads `.so`/`.dylib`/`.dll`, speaks binary flat-arena messages, and has `publish_blob`, `send_message`, `async_result`, `grant_file`/`revoke_file` | `aerogel/src-zig/native.zig:82`, `bridge/host_api.zig` |
| A native library can be written in **pure Zig** — "flat-arena messages, no codegen" — **note**: it uses `std.c.malloc`/`std.c.free`, so it links libc (won't load in `aerogel-nolibc`) | `aerogel/runtime/aerogel.zig`, `src-zig/native.zig:6-16` |
| Multi-library loading is implemented and tested across `app.zig`, `hosted_app.zig`, `packager/`, `bridge.zig`, `manifest.zig`, `blobs.zig`, and `host_api.zig` | `tests/native_multi.zig` |
| **`aerogel.callRaw(name, bytes)`** (renamed from `callFn`) is the raw-byte escape hatch. **`aerogel.call(name, input)`** schema-encodes binary calls for native libraries, *and* sends JSON-RPC when `fn.inputType === "json"` | `browser/shim.js:218-244`, `packager/typegen.zig` |
| **Compiled-in Zig capabilities** return `!void`, any JSON-serializable `T`, or `aerogel.JsonRaw` (with an optional call-scoped `arena` parameter). `md-launch` now uses Zig capabilities (`apps`, `open`, `chat`) — custom `POST /_md/call/*` has been removed | `src-zig/capability.zig`, `launch/src/host.zig`, `docs/library.md` §5 |
| **Built-in FS** now includes root-scoped, symlink-safe **`fs_search`** and **`fs_preview`** (reusing `src-zig/files/preview.zig` + `grants.zig` with `(dev, ino)` identity checks), replacing the separate `libfiles.so` | `src-zig/files/builtin_fs.zig`, `src-zig/files/preview.zig`, `docs/builtin_fs.md` |

### Decisions taken

| Question | Decision | Why |
|---|---|---|
| What form is the shared capability? | **A native shared library** (`aerogel/native-files/` → `libfiles.so`), written in Zig with aerogel's Zig native runtime | Capabilities shared with packaged apps (`diskspace`) must be `.so`s. Named `native-files/` to avoid confusion with existing `aerogel/src-zig/files/` (`grants.zig`, `builtin_fs.zig`). One implementation, one binary contract |
| How do both apps load it when diskspace already has one library? | **Aerogel gains multi-library support** — load every path in `loadLibrary`, function ids and owner tracking span libraries | Otherwise diskspace would have to merge the shared code into its own `.so` and it would no longer be a shared library |
| Wire format | **Binary messages** (the library ABI as it is), called via `aerogel.call(...)` with one generated TS client checked into `@aerogel/ui` | Both pages speak the same contract; no JSON-dispatch change needed in the bridge |
| What about `md-launch`'s existing `POST /_md/call/*`? | `capability.zig` now supports returning JSON values (and `arena` parameter). Keep `POST /_md/call/*` only if startup measurement shows WS handshake hurts; otherwise `apps.*`/`open.url`/`chat.open` can move onto a Zig `Capability` so `md-launch` uses one bridge | Avoids maintaining two RPC paths in `md-launch` once WS is already open for `libfiles.so` |
| How the page reads preview bytes | The library calls `grant_file` for the previewed file; the page fetches `fileUrl(token)` | One mechanism, `Range` support, video seeks; no per-app file routes |
| Does the launcher call the model? | **No.** The AI row is only "Ask Nemotron: &lt;question&gt;" | No API call per keystroke, no key in the launcher |
| How is the AI row triggered | `prefix: "@ai "` (the `prefix` field math uses for `=`) plus automatically when nothing else matched | Reuses the existing prefix mechanism; bangs keep `!` |
| "Nothing else matched" | New `fallback?: boolean` on `Mode`; the router hides fallback rows unless no other mode scored ≥ `score.match(0.5)` | `claim` cannot know what other modes found, so the gate belongs in the router |
| Where the model runs | `bunx cmd -p … --output-format json` (Command Code CLI), via the user's existing login, with a rich-Markdown system prompt on the first turn | No key to store; NDJSON frames carry `finalText` and `sessionId` for follow-ups; `bunx cmd` avoids requiring `node` on `PATH` |
| Swapping to a web API | `Provider` union in `chat/src/provider.zig` (`cli`, `http`), chosen by `~/.config/md-chat/provider.json` | NVIDIA/NIM becomes a second arm of the same interface; no page change |
| Shared TS and shared preview UI | `@aerogel/ui` gains `./files` (types + client) and `./preview` (the preview pane) | Both apps depend on `@aerogel/ui` already; one shared component set |

---

## 2. Phase A — the shared files capability (aerogel repo)

Lives in the aerogel repo, because that is the only repository both sides can reach.

### A.1 `aerogel/native-files/` — the capability as a native library

(Lives under `aerogel/native-files/` rather than `aerogel/files/` so it is not confused with `aerogel/src-zig/files/`, which holds `grants.zig` and `builtin_fs.zig`.)

Zig sources using `aerogel/runtime/aerogel.zig`:

```zig
const aerogel = @import("aerogel");   // runtime/aerogel.zig

pub const SearchRequest = struct { query: []const u8, limit: u32 = 50 };
pub const Match = struct { path: []const u8, name: []const u8, size: u64, mtime_ms: i64, kind: u8 };
pub const SearchResponse = struct { generation: u32, matches: []Match };
pub const PreviewRequest = struct { path: []const u8 };
pub const PreviewResponse = struct { path: []const u8, kind: u8, text: []const u8, token: u32, size: u64 };

fn search(arena: *aerogel.Arena, req: *const SearchRequest) !SearchResponse { … }
fn preview(arena: *aerogel.Arena, req: *const PreviewRequest) !PreviewResponse { … }

const _exports = aerogel.exportLibrary(.{
    .functions = .{ .files_search = search, .files_preview = preview, .files_open = open },
    .on_message = onMessage,
});
comptime { _ = _exports; }
```

- **The core** (index, walk, kinds, previews, ZIP reading) is plain Zig with no aerogel dependency,
  so it is unit-testable without a host:
  - `classify(path) → kind` (text, code, image, video, pdf, office, archive, binary) with the MIME
    type and the highlight language per extension.
  - `buildIndex(roots)`: `XDG_DOCUMENTS_DIR`, `XDG_DOWNLOAD_DIR`, `XDG_PICTURES_DIR`,
    `XDG_VIDEOS_DIR`, `XDG_MUSIC_DIR`, `$HOME` — depth-limited, skipping `.*`, `node_modules`,
    `.git`; `fd`/`fdfind` when it is on `PATH` is the fast path.
  - `preview(path)`: text/code head (≤ 256 KB), office text and embedded media, archive entry list,
    hexdump for binary.
  - `readZip(path)`: central directory + `std.compress.flate` — docx (`word/document.xml`), xlsx
    (`xl/sharedStrings.xml` + `xl/worksheets/*.xml`), pptx (`ppt/slides/slideN.xml`), plus
    `word/media/*` and `ppt/media/*`. No external `unzip` needed.
- **Threads**: the index is built on the library's own worker thread (like diskspace's C scanner
  does), so a search never blocks the host's loop.
- **Events**: `send_message("files.progress", …)` for index progress; the page listens with
  `aerogel.onMessage`.
- **File grants**: `preview` calls `grant_file` for the file it is previewing, so the page fetches
  the bytes with `fileUrl(token)` — `Range` included, so video seeks.
- **Sandbox compatibility**: `diskspace` runs with Landlock enabled (`sandbox.enabled = true`) while
  `md-launch` runs with `sandbox.enabled = false`. Avoid failing if `fd` cannot be spawned or a
  directory is unreadable under Landlock.
- **Message struct names**: prefix exported struct names (e.g. `FilesSearchRequest`,
  `FilesPreviewResponse`) so they do not collide with structs from other loaded libraries in the
  flat manifest schema.

### A.2 `aerogel/build.zig` — build the library

A `files-native` step beside the existing `diskspace-native` / `gsnode-native` steps
(`aerogel/build.zig:196-234`): `b.addLibrary(.{ .name = "files", .linkage = .dynamic })` with
`link_libc = true` (required by `runtime/aerogel.zig`'s `std.c.malloc`/`std.c.free`) →
`aerogel/native-files/libfiles.so` (Linux first; macOS `.dylib` and Windows `.dll` variants follow
the same pattern as the other native libraries).

### A.3 Aerogel: load more than one library

Every single-library assumption that must become list-aware:

- `src-zig/native.zig`: `NativeCapability.load` opens one path; keep a list of loaded libraries
  (each owning its own `dll`, sync/async tables, messages, and `host_api` slot).
- `src-zig/bridge/caller.zig`: function ids span libraries (library 0 sync, library 0 async,
  library 1 sync, …) — `checkBuiltinCollisions`, `findJson`, `nativeFunctionCount`, `listFunctions`,
  `resolve`, `call`, and `freeOutput` become list-aware and track the **owning library index** so
  outputs are freed with the library's own `__aerogel_free_ptr`.
- `src-zig/bridge/host_api.zig`: install a per-library `ctx` (pairing `*BridgeServer` + library
  index) instead of a single `ctx = self`. Otherwise `asyncResultCb` / `deliverAsyncResult` and
  `publishBlobCb` cannot tell which library allocated a buffer — freeing lib B's memory with lib A's
  `__aerogel_free_ptr` is a cross-allocator free bug / UB.
- `src-zig/bridge/blobs.zig`: store the owning library reference/index on each `Blob` instead of a
  single `native: ?*NativeCapability`, and release owned blobs through that library's `freeOutput`.
- `src-zig/bridge/manifest.zig`: currently checks a single `if (self.native) |nat|` — change it to
  iterate **every** loaded library's `messages.items` (and reject or warn on duplicate message struct
  names across libraries, since `AEROGEL.compileSchema` takes a flat list).
- `src-zig/bridge/bridge.zig`: update `native`, `nativeListens`, `handlePageMessage`,
  `deliverAsyncResult`, `attachBuiltinFs`, `deinit`, and `pending_async` (track owning lib index
  alongside `Peer`) to handle a slice of libraries.
- `src-zig/app.zig:217-219`, `src-zig/daemon/hosted_app.zig:217-219`,
  `src-zig/packager/cli.zig:251`: load **every** path in `loadLibrary`, not just `libs[0]`.
- `src-zig/packager/package.zig`: currently stores a single `_temp_native_path` and `_mem_image` —
  update packaging and extraction to store/extract **all** native libraries and clean up all of them.
- `docs/library.md` §5 and `docs/bridge.md`: document that a capability may be a shared library or a
  compiled-in Zig capability (which can now return JSON values), that several shared libraries may
  be loaded, and that schema-encoded binary calls use `aerogel.call` while raw-byte calls use
  `aerogel.callFn`.

### A.4 The shared TS client

- `aerogel-tool types --library aerogel/native-files/libfiles.so` → the generated client, checked into
  `aerogel/ui/src/files.ts` and exported as `@aerogel/ui/files` — one file both apps import.
- `aerogel/ui/src/files.ts` also carries the shared model: `searchFiles`, `previewFile`,
  `openFile`, and the `kind` → renderer mapping.

### A.5 Tests

- `aerogel/tests/files.zig`: kind classification per extension, ZIP central-directory parsing, and
  docx/xlsx/pptx text extraction from a small archive built in the test.
- `aerogel/tests/native_multi.zig`: two libraries loaded, ids spanning them, per-library `freeOutput`
  ownership for async replies and blobs, duplicate message-name detection, permissions, and the
  manifest listing both.

---

## 3. Phase B — md-launch uses the capability (minidesktop repo)

### B.1 Loading it

- `launch/build.zig` / `launch/build.zig.zon`: no change needed for the library itself — it is
  loaded at runtime — but the install must ship it.
- `launch/src/main.zig`:
  - `.config.loadLibrary` — resolved **from the executable's own path**
    (`std.process.selfExePath`), so an installed `md-launch` finds `libfiles.so` next to it, and a
    checkout run finds it in the checkout. The path is absolute, not relative to the cwd.
  - `.permissions.functions` is currently `&.{}` — an empty allow-list, which denies everything,
    capability calls included. It must name the library functions (`files_search`, `files_preview`,
    `files_open`) — the exact names the export table uses.
  - The CSP gains what the preview needs: `script-src 'self' 'wasm-unsafe-eval'` and
    `worker-src 'self' blob:` for the pdf.js worker.
- `launch/Makefile` / `install.sh`: install `libfiles.so` next to `md-launch` in `$(PREFIX)/bin`.

### B.2 The mode (`launch/src/modes/files.ts`)

- Claims input that looks like a file: contains `/`, starts with `~`, or ends in an extension
  (`/\.[a-z0-9]{1,5}$/i`); plus an explicit `prefix: "@file "` for a name-only search.
- `results()` calls `files_search` through the shared client and ranks with `fuzzysort` (already a
  dependency) on the basename; rows score `score.match(quality)`, so a good path match outranks
  the web fallback.
- The preview follows the selected row: `files_preview` → the shared `PreviewPane`; binary kinds
  read their bytes from the grant token the library returned.

### B.3 The preview pane (`ui/launch/`)

- `ui/launch/launch.tsx`: two-column layout — results left, preview right; the preview follows the
  selected row (hover or arrow keys). The window grows from 640×440 to about 1080×640 (the `.widget`
  options in `launch/src/main.zig`); the preview column only takes space when a file row is selected.
- The pane itself is the shared `PreviewPane`; `ui/launch/` only wires it.
- `launch/package.json` gains `highlight.js`; pdf.js stays vendored per app (`pdf/vendor/pdfjs`,
  v6.5.438) and is handed to `PreviewPane` as its `renderers.pdf` prop, so the shared package stays
  light and does not depend on pdf.js.

### B.4 The shared preview component (`aerogel/ui/src/preview/`)

`PreviewPane.tsx` + `preview.module.css`, rendering by kind: text/code (highlight.js, injected by
the app), image, video, archive/binary, and a `renderers.pdf` prop for the app's own PDF renderer.
CSS transitions between kinds, honouring `prefers-reduced-motion` (the
`ui/bar/panels/Popout.module.css` pattern).

### B.5 Tests

- `launch/tests/modes.test.ts`: the files mode claims paths and extensions, leaves a plain word
  alone, and ranks results.
- `launch/tests/router.test.ts`: the fallback gate (below).

---

## 4. Phase C — md-diskspace uses the same capability (diskspace repo)

- `aerogel/diskspace/aerogel.cfg.json`: `"loadLibrary": ["./native/libnative.so", "../aerogel/native-files/libfiles.so"]`
  — with multi-library support, the scanner and the shared capability sit side by side.
  `permissions.functions` gains `files_search`, `files_preview`, `files_open`; the existing seven
  exports stay.
- `aerogel/diskspace/src/components/SearchBar.tsx` today filters **only the open folder**
  (`entries.filter(…)`, `MAX_RESULTS = 10`). It gains the shared search on top: the same
  `@aerogel/ui/files` client and the same `PreviewPane`, so a hit found anywhere on disk previews
  exactly as it does in md-launch.
- `aerogel/diskspace/src/lib/fileKinds.ts` (its own file→kind table) is replaced by the shared
  `classify` — one table, one place to fix it.
- The C scanner, its generated `src/aerogel-types.ts` and the rest of the app are untouched.

---

## 5. Phase D — the AI mode and the chat window (minidesktop repo)

### D.1 The fallback gate

- `launch/src/mode.ts`: add `fallback?: boolean` ("shown only when nothing else matched") and
  `export const matched = 1.5;` — the score at which a row counts as a real match
  (`score.match(0.5)`; apps' fuzzy quality already uses 0.5 as its floor).
- `launch/src/router.ts`: keep each mode's items per mode; the shown list is the items of every
  non-fallback mode **plus** the items of fallback modes *only if* no non-fallback mode produced a
  row with `score >= matched`. Re-evaluated whenever a late result arrives, since apps and math
  can answer after the AI row would first appear.

### D.2 The AI mode (`launch/src/modes/ai.ts`)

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

- `launch/src/host.ts` + `launch/src/host.zig`: add `"chat.open": (args: { prompt: string }) => void`,
  which does `spawnDetached("md-chat", "--prompt", prompt)`; a missing `md-chat` surfaces as an error
  in the launcher's footer.
- `launch/src/modes/index.ts`: `[bangs, math, apps, ai, web]` — `ai` **before** `web`, so the AI row
  is first when both show (the sort is stable; list order decides ties).
- `ui/launch/ModeIcons.tsx`: add `ai: <Sparkles />`.

### D.3 `md-chat`, the chat window

New tool `chat/`, modelled on `dialog/` (a Zig app that embeds its own page):

```
chat/build.zig, build.zig.zon, Makefile, package.json, vite.config.ts, index.html, tsconfig.json
chat/src/main.zig        # CLI: --prompt <text> | --resume <session>
chat/src/chat.zig        # aerogel.App.init, middleware, embedded assets, spawns the provider, streams events
chat/src/provider.zig    # the Provider union: cli | http
chat/src/app.ts          # page bootstrap: state, event listeners
ui/chat/App.tsx, Message.tsx, chat.module.css
```

Registered in the root `Makefile` (`TOOLS`), `install.sh`, and the root `package.json`
(`workspaces`, `build`, `typecheck`); `VISION.md` gets a row.

**The provider interface** (`chat/src/provider.zig`):

```zig
pub const Reply = struct { text: []const u8, session_id: ?[]const u8 };
pub const Provider = union(enum) { cli: Cli, http: Http };
```

- **CLI arm (default)**: spawn `cmd` (configurable: `{"command": "cmd"}`; `bunx command-code` works
  too by putting that in the config), arguments `-p <prompt> --output-format json`, plus
  `--resume <id>` for a follow-up. The last `{"type":"result", …}` frame carries `finalText` and
  `sessionId`; earlier frames are progress.
- **HTTP arm (stub, wired)**: the same interface, POSTing to the NVIDIA NIM endpoint
  (`https://integrate.api.nvidia.com/v1/chat/completions`) with the model and key from
  `~/.config/md-chat/provider.json` or `NVIDIA_API_KEY`; SSE `data:` deltas map onto the same
  `delta` events. This is the swap the user asked for, and it needs no page change.
- Config: `~/.config/md-chat/provider.json` — `{"provider": "cli", "command": "cmd", "model": "…"}`
  — outside the repo.
- Streaming to the page: `bridge.outbox.sendEvent("delta", …)` / `sendEvent("done", …)`, the pattern
  `dialog/src/dialog.zig` already uses for `progress`/`output`; the page listens with
  `aerogel.onMessage`.

**Rich rendering** (`ui/chat/`): markdown via `marked` + **DOMPurify** (the repo has no sanitizer
today and no `dangerouslySetInnerHTML` precedent, so both are added deliberately), code blocks via
`highlight.js` (regex based, no `eval`), images from markdown URLs, animation through CSS
transitions and keyframes plus native animated SVG/GIF/video. Mermaid (diagrams) and KaTeX (math)
are follow-ups in the same `Message.tsx` slot — Mermaid needs a vendored bundle and `frame-src` for
a sandboxed iframe, à la `ui/pdf/App.tsx`.

**The window**: a normal window (~900×700), `TitleBar` from `@aerogel/ui`, message list, input at
the bottom, Enter sends, `sessionId` kept for follow-ups. `--prompt` sends the first message.

---

## 6. Order of work, and which repository each step lands in

| # | Step | Repository |
|---|---|---|
| 1 | `aerogel/native-files/` (the shared capability library) + `aerogel/build.zig` step + tests | **aerogel** |
| 2 | Aerogel: load several libraries (`native.zig`, `caller.zig`, `host_api.zig`, `blobs.zig`, `manifest.zig`, `bridge.zig`, `app.zig`, `hosted_app.zig`, `packager/`) + docs | **aerogel** |
| 3 | `@aerogel/ui`: `./files` (types + client) and `./preview` (the preview pane) | **aerogel** |
| 4 | md-launch: load the library, `files` mode, preview pane, permissions, CSP, install | **minidesktop** |
| 5 | md-diskspace: `loadLibrary` with both libraries, SearchBar + PreviewPane, shared kinds | **diskspace** |
| 6 | Router fallback gate + `ai` mode + `chat.open` | **minidesktop** |
| 7 | `chat/` tool: CLI provider, markdown/code rendering | **minidesktop** |
| 8 | HTTP provider arm (NVIDIA NIM) | **minidesktop** |
| 9 | Mermaid + KaTeX in the chat | **minidesktop** |

The aerogel repo is a git submodule of minidesktop and diskspace a submodule of aerogel: each step
is a commit in its own repository, and steps 1–3 land before the two that use them.

---

## 7. Verification

- `make -C aerogel test` (or `zig build test` in `aerogel/`) — the new `files` unit tests and the
  multi-library test.
- `make -C launch test` — Zig unit tests plus `bun test tests` (router gate, mode routing).
- `make -C launch install && make -C chat install`, then by hand:
  - `md-launch`, type `what is a monad` → the AI row appears (no app matched), Enter opens the chat
    window with an answer; `@ai …` forces it even when an app matches.
  - `md-launch`, type `report.pdf` → the file row appears and the preview shows the PDF;
    `notes.py` shows highlighted code; `clip.mp4` plays and seeks; `sheet.xlsx` shows its cells;
    `deck.pptx` shows slide text.
  - Typing an app name offers no AI row.
  - `md-diskspace` → Ctrl+F finds a file outside the open folder and previews it the same way.
- `make -C launch reload` / `make -C chat reload` restart the tools after a change.

---

## 8. Risks and things to watch

- **Multi-library loading is the riskiest part**: function ids span libraries, the manifest and the
  permissions must list them all, `host_api.zig`/`blobs.zig`/`bridge.zig` must track the owning
  library per async reply and blob (to avoid freeing lib B's memory with lib A's
  `__aerogel_free_ptr`), message struct names must not collide in the flat manifest schema, the
  packager must extract every native library, and the daemon path must match the standalone path.
- **Finding the library at runtime**: md-launch has no `.so` today; the path must be resolved from
  the executable's own path, and the install must place the file next to the binary.
- **`permissions.functions` is an allow-list**: md-launch sets it to `&.{}` (not `null`), which
  denies all non-builtin functions — the library function names have to be listed explicitly.
- **Sandbox asymmetry**: `md-launch` runs with `sandbox.enabled = false` while `diskspace` enables
  Landlock (`sandbox.enabled = true`). `libfiles.so` must handle both gracefully.
- **Two RPC paths in `md-launch`**: today `launch/src/host.zig` serves `POST /_md/call/*`. Adding
  `libfiles.so` opens the Aerogel WS bridge as well. Because `capability.zig` now supports returning
  JSON values, `apps.*`/`open.url`/`chat.open` can optionally move onto a Zig `Capability` so the
  app uses one bridge — keep `POST /_md/call/*` only if startup measurement shows the WS handshake
  hurts first paint.
- **libc dependency**: `runtime/aerogel.zig` uses `std.c.malloc`/`std.c.free`, so `libfiles.so`
  links libc and will not load in `aerogel-nolibc` (`checkLibcDependency` in `native.zig`).
- **The fallback gate is a routing change**: it touches every mode. The existing
  `launch/tests/modes.test.ts` expectations must keep passing; the new gate is tested beside them.
- **pdf.js in the launcher** grows the embedded assets; the pdf.js files are vendored on disk
  rather than inlined into `app.js`.
- **`fd` may not be installed**: the Zig walk is the fallback, slower on a big home directory —
  hence the worker thread and the result cap.
- **Office formats**: the preview is text plus embedded images, not a layout-accurate render.
  Rendering those faithfully would mean LibreOffice; that is a separate decision.
- **The CLI provider gives the final text in one piece** (Command Code's NDJSON carries no text
  deltas); only the HTTP arm can stream token by token. The UI is written for both.

---

## 9. Open questions

- **JSON-typed library functions**: the manifest and `shim.js` already allow a library function with
  `inputType: "json"` (called by name via `aerogel.call`), but `bridge.zig:233-253` only resolves
  compiled-in capabilities and built-in `fs_*` for JSON calls. Unlike `Capability.run` (which runs
  on the loop), native library calls must go through the queued `caller.zig` path with
  `req.json = true` (like `builtin_fs`) and define how the `.so` returns a JSON buffer. Worth doing
  as a separate, small aerogel change if hand-written clients are preferred over generated types.
- **Keep or replace `md-launch`'s `POST /_md/call/*`**: now that `capability.zig` supports JSON
  return values, migrating `apps.*`, `open.url`, and `chat.open` removes the bespoke HTTP layer at
  the cost of waiting for WS upgrade + `aerogel.hello` on startup. Measure first paint after adding
  `libfiles.so` to decide.
- **How much of the chat's rendering to build now**: Mermaid and KaTeX are listed as follow-ups;
  if "diagrams and animation" are wanted in the first cut, they move up and the chat app's CSP
  grows `frame-src 'self' blob:`.
