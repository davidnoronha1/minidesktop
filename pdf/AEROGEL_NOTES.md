# Aerogel Notes & Gaps Found While Building `md-pdf`

Recorded while building `md-pdf` against `/home/david/Projects/aerogel` (unmodified) with Zig 0.17.1 and Chromium 159.0.8154.58.

## Bugs / Gaps in Current Aerogel

1. ~~**`mime.zig` is missing modern web MIME types (`.mjs`, `.wasm`, `.ftl`, `.webmanifest`, `.ttf`, `.icc`).**~~ **FIXED on `file-capability`**: added `.mjs` (`text/javascript`), `.js` (`text/javascript`), `.wasm`, `.ftl`, `.webmanifest`, `.ttf`, `.icc`, `.woff2`, `.bcmap` to `src-zig/util/mime.zig` and removed `md-pdf`'s MIME middleware workaround.

2. **No public API to register middleware before built-ins in `aerogel.App`.**
   - `App.init()` registers `bridge` and `file_server` before returning `app.server`. To insert middleware between `bridge` and `file_server` (needed for #1 and `/_mdpdf/*`), `md-pdf` mutates the public `srv.middlewares` `ArrayList` directly.
   - **Suggested fix**: add `before_defaults` middleware hooks to `App.Options`, or expose `HTTPServer.insertMiddleware(...)` / fix `mime.zig`.

3. **`Config.validate()` rejects `port: 0`.**
   - `src-zig/config.zig:207` returns `error.InvalidPort` when `port == 0`, even though `HTTPServer.init()` / `Listener.bindAndListenWithFallback()` supports OS-assigned ephemeral ports.
   - **Workaround in `md-pdf`**: `src/main.zig` binds a throwaway loopback socket to port `0` to pick a free port before calling `App.init()`. (Note: still has a tiny TOCTOU race.)

4. ~~**Origin mismatch (`localhost` vs `127.0.0.1`) breaks `Blob` URL fetches.**~~ **Fixed for `/_aerogel/file/<token>` on `file-capability`**: `FileGrants.handleRequest` echoes CORS headers for the app's own origin and matching loopback alias (`localhost`/`127.0.0.1`), and `md-pdf` uses same-origin paths for `/_aerogel/file/<token>`. (`serveBlob()` itself is unchanged.)

5. **PWA `findInstalledAppId()` ignores origin/port.**
   - `src-zig/protocol/pwa.zig:188` returns the *first* 32-character directory found under `<profile>/Default/Web Applications/Manifest Resources/` without checking which origin/manifestId it belongs to.
   - With ephemeral ports (needed so two `md-pdf` windows don't collide), `pwa: true` installs a PWA for launch #1's port and on launch #2 tries to launch `--app-id=<old_port_app_id>`, breaking multi-launch and multi-window workflows. It also adds a headless Chromium pre-install pass on first run.
   - **Workaround in `md-pdf`**: keeps `pwa: false` (`--app=<url>`) today while still shipping `manifest.json` (`display_override: ["window-controls-overlay"]`) and WCO CSS so PWA mode can be turned back on once aerogel fixes origin-keyed lookup or serves from a shared daemon origin.

6. **Landlock `sandbox.zig` limitations for per-file access.**
   - `src-zig/security/sandbox.zig:208` opens every `allowRead` / `allowWrite` path with `O_RDONLY` and adds **directory-only** access rights (`LANDLOCK_ACCESS_FS_READ_DIR`, `MAKE_REG`, `MAKE_DIR`, `REMOVE_FILE`, `REMOVE_DIR`), ignoring the `landlock_add_rule` return value. Passing a single regular file path fails with `EINVAL` silently.
   - `LANDLOCK_ACCESS_FS_REFER` is not handled (fine for same-directory atomic `rename(2)`, would block cross-directory rename).
   - `applySandbox()` is called in `App.wait()` (after `App.start()` spawns the HTTP server thread and Chromium), which works nicely to isolate native I/O while letting the HTTP server read `dist/`. However, it cannot be widened dynamically if a user opens a different file from an in-app open-file screen after launch.
   - **Workaround in `md-pdf`**: when launched with a file argument, grants `allowRead` = `[app_dir, pdf_dir]` and `allowWrite` = `[pdf_dir]` (the directory is required anyway for atomic temp-file + rename). When launched with no arguments, falls back to allowing `$HOME` and `/tmp`. Confirmed live in E2E testing: `Landlock ABI v7` blocks `open_file("/etc/hosts")` with `errno 13 (Permission denied)`.

7. **`runtime/aerogel.zig` `AG_BLOB_OWNED` allocator header footgun.**
   - `__aerogel_free_ptr(ptr)` calls `gpaFree(ptr)`, which reads a `usize` capacity header located immediately *before* `ptr`.
   - `aerogel.aerogel_allocator.alloc()` does **not** write that header. Passing a buffer allocated via `aerogel_allocator` to `arena.blob(..., AG_BLOB_OWNED)` would corrupt memory when `serveBlob()` frees it.
   - **Workaround in `md-pdf`**: allocates PDF blob buffers through a separate `aerogel.Arena` (`init` -> read directly into `buf[0..len]` -> `takeBuf()`), whose pointer carries the exact `gpaAlloc` header.
   - Also, `ag_blob` / `Arena.cap` are `u32`, capping single blobs at 4 GiB.

8. ~~**JS -> native large payload path (`save_file`).**~~ **FIXED on `file-capability`**: added `/_aerogel/file/<token>` file capability (`src-zig/files/grants.zig`) with bounded 256 KiB `pread` range streaming (`206`, `416`, `If-Range`, `If-None-Match`), streaming atomic `PUT` saves (`If-Match`, `412`), and incremental append-style `PUT` (`X-Aerogel-Base-Length` + `X-Aerogel-Base-Sha256`, `copy_file_range(2)`, `409` fallback). `md-pdf` now uses it for all opens and in-place saves; `save_file` over WS is retained only for creating a new destination file on **Save As Copy**.

9. **First-load CDP shim warning & duplicate page load.**
   - In GUI runs (`md-pdf testdata/sample.pdf`), aerogel injects the shim via `Page.addScriptToEvaluateOnNewDocument` *after* spawning Chromium to `--app=<url>`. Logs show an initial rejected WebSocket connection from `origin 'null'` before the document commits and connects cleanly:
     `[WARN] Rejected bridge connection from disallowed origin 'null' (expected 'http://localhost:42235')`
   - Avoiding this wasted connection / initial double load would shave latency off cold start.

10. **Docs drift.**
    - `CLAUDE.md` still references C# filenames (`JSApi.cs`, `Bridge.cs`, `Program.cs`) and `bun run dev` in `docs/new_microapp.md`.
    - `runtime/aerogel.zig` has no `AEROGEL_EXPORT_ASYNC` helper yet (only sync `fnDef`), though `open_file`/`save_file` are fast enough synchronously on local SSDs.

## Requirements for Shared Daemon Mode (`daemon-mode`)

To move `md-pdf` onto aerogel's shared warm-host daemon with minimal change (keeping `dist/` self-contained with `aerogel.cfg.json`, `native/libnative.so`, and web assets):

1. **Passing launch arguments to a window / already-open app**:
   - Currently `md-pdf` passes the CLI file path via `GET /_mdpdf/init`. In daemon mode, the host should pass per-window launch arguments (e.g., `?file=<encoded_path>` query string or a host-pushed `onMessage("launch", ...)` / manifest field) to the app window.
   - `web/md-pdf.js` already checks `?file=` before falling back to `/_mdpdf/init`.
2. **Single window per file**:
   - Calling `md-pdf foo.pdf` when a window already has `realpath(foo.pdf)` open should focus/raise that existing window instead of spawning a duplicate (to avoid conflicting unsaved edits on the same PDF).
   - This needs a window registry keyed by `(appId, canonical_arg)` in the daemon.
3. **Per-window (not per-daemon) file permissions**:
   - Because Landlock is irreversible per-thread/process, a shared daemon hosting multiple apps/windows cannot apply one PDF directory's Landlock ruleset to the whole daemon.
   - Needed: either per-window sandboxed worker processes (each serving one `(app, file)` grant) or a capability/broker model where the daemon grants each window access only to the path(s) authorized by its launcher / an OS file picker portal.
4. **Origin-stable PWA / Window Controls Overlay**:
   - A shared daemon listening on a fixed localhost port solves #5 above so `pwa: true` with Window Controls Overlay can work cleanly for `md-pdf` without headless re-installs or port collisions.
5. **Cold-start baseline (current one-host-per-app model)**:
   - GUI launcher (`./zig-out/bin/md-pdf testdata/sample.pdf`, ReleaseFast, Wayland + `/usr/bin/chromium` 159 via CDP pipes, Landlock ABI v7, `open_file` blob -> pdf.js v6.5.438 render page 1): **728.5 ms**.
   - Pre-spawned headless Chromium test (`--no-browser` server + separate headless Chromium): **554.3 ms** (from server `t0` to first rendered page).
   - Target in `VISION.md` with warm daemon: ~100 ms.
