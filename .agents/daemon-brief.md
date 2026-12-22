You are adding a shared **daemon mode** to aerogel. Work ONLY in the git worktree /home/david/Projects/aerogel-daemon (branch `daemon-mode`). Do not touch /home/david/Projects/aerogel (the main checkout; another agent builds against it) or anything under /home/david/Projects/minidesktop except reading VISION.md. Don't run sudo. Commit your work on the `daemon-mode` branch in small logical commits if git identity allows it; if it doesn't, leave the changes uncommitted and say so. Never push.

## Context
Read first: /home/david/Projects/minidesktop/VISION.md (why this exists), then in the worktree: CLAUDE.md, README.md, PWA.md, docs/library.md, docs/bridge.md, docs/new_microapp.md, src-zig/lib.zig, app.zig, main.zig, browser/launch.zig, protocol/cdp.zig, protocol/bidi.zig, bridge/bridge.zig, server/http_server.zig, native.zig, config.zig, security/.

Today aerogel runs **one host process per app**: each app launch spawns its own Chromium (cold start), its own HTTP server and bridge, and loads one native library. minidesktop wants many small, independent tool launchers (e.g. `md-pdf file.pdf`) that share **one warm host**, so opening a window costs about 100 ms instead of a cold browser start. Installing one tool must not require installing a "platform", so the daemon starts on demand and exits when idle.

## What to build
1. **Daemon host** (`aerogel daemon`, or a separate `aerogeld` binary, your choice; justify it). One long-lived process that owns:
   - one Chromium instance with its own isolated profile, attached once over CDP (prefer `--remote-debugging-pipe`, which PWA.md says the PWA domain requires);
   - one HTTP server + bridge that routes per app. Each app must get a **distinct origin** for storage/permission isolation. Preferred: `http://<app-id>.localhost:<port>/` with Host-header routing (Chromium resolves *.localhost to loopback); fall back to a port per app if that doesn't work. Strict Origin validation and per-app bridge secrets stay as they are today;
   - per-app native modules, loaded lazily via dlopen the first time an app is launched, each with its own permission set. Landlock is per-thread, so each app's native calls run on that app's own sandboxed worker thread. Native calls stay serialized per app (as today), not globally.
2. **Control socket**: `$XDG_RUNTIME_DIR/aerogel/daemon.sock` (mode 0600, check peer uid with SO_PEERCRED). A small, versioned request protocol: `launch {app config path or app dir, argv, cwd, env subset}` → open a window for that app; plus `ping`, `list`, `shutdown`. Launch args (e.g. the file to open) must reach the page. Define how: e.g. a `launch` message pushed over the existing pub/sub (`ag_send` / `onMessage`) and/or query params, plus a JS API like `window["🦆"].launchArgs` / `onLaunch(cb)` for a second launch into an already-open app.
3. **Window opening**: a new window in the already-running browser via CDP `Target.createTarget` (`newWindow: true`), or `PWA.launch` for apps with `"pwa": true` (standalone window, Window Controls Overlay). Inject the bridge shim into each new target as the standalone mode does. Apps may opt into "single instance": a second launch focuses or reuses the existing window and delivers the new args to it instead of opening another one.
4. **Client API for launchers** in lib.zig (e.g. `aerogel.client.launch(...)`): connect to the socket; if no daemon is running, spawn it detached (setsid, handle the race when two launchers start at once with a lock file), wait for the socket, then send `launch`. Provide a fallback: if the daemon can't start, or the app sets `"daemon": false` / env `AEROGEL_NO_DAEMON=1`, run standalone exactly as today. A launcher should be a few lines of Zig and a tiny binary.
5. **Lifecycle**: track windows per app (Target.targetDestroyed / detachedFromTarget). Unload or keep native modules per a config choice. Exit the daemon after a configurable idle timeout with no windows open; shut Chromium down cleanly. If Chromium crashes, restart it on the next launch instead of wedging. If the user closes the last browser window, nothing should leak.
6. **Standalone mode must keep working unchanged.** Existing apps and configs (demos/bridge_demo, demos/install_demo) must still build and run as before. `callFn`'s signature is a contract (see CLAUDE.md) and must not change.

## Verify (report actual output)
- `zig build` and `zig build test` pass. Add unit tests for the control protocol parsing, origin/Host routing and idle-timer logic.
- Run demos/bridge_demo through the daemon with /usr/bin/chromium on this machine (niri, Wayland): first launch (cold, daemon autostarts), second launch (warm), and a launch of a second, different app (a copy of bridge_demo with a different appId is fine). Measure the time from launcher exec until the page's bridge is connected for cold vs. warm, and report the numbers.
- Check that two apps really have different origins and can't use each other's bridge secrets or functions.
- Check that the idle exit and Chromium-crash recovery work.

## Docs
Write docs/daemon.md (architecture, socket protocol, origin scheme, lifecycle, security model, how a launcher uses it, limitations) and update CLAUDE.md / README.md briefly.

## Report back
Concise report: design decisions with reasons, what's built, test results with actual output, cold vs. warm timings, what's untested or known broken, and what a tool like minidesktop's md-pdf (pdf viewer: file arg, single window per file, atomic save to the file it was given) must do to switch to daemon mode.
