Task: let md-bar share aerogel's daemon Chromium. Repo /home/david/Projects/minidesktop; aerogel is the submodule
aerogel/ (branch app-window). Read aerogel/CLAUDE.md, aerogel/docs/daemon.md, docs/platform.md, WL_PROXY_DESIGN.md,
bar/README.md and bar/src/main.zig first.

Part 1, aerogel (generic; must not mention Wayland, niri, bars or minidesktop; stays portable, OS calls only in
src-zig/platform/):
- New control command "window": {"v":1,"cmd":"window","url":"http://localhost:PORT/path"}. The daemon opens that URL
  as a plain app window of its own Chromium. CDP cannot create app windows, so once the browser is running spawn
  `<browser> --user-data-dir=<daemon profile> --app=<url>` (NOT through the wrapper): it hands the URL to the running
  browser and exits. Find the new target over CDP. No bridge shim, secret or file token is injected: the page belongs
  to the caller. Accept only http URLs on localhost, 127.0.0.1 or *.localhost, and never the daemon's own port.
- The window's lifetime is tied to the control connection: reply {"ok":true,"targetId":..} once open, keep the
  connection open, send one line {"event":"closed"} and close it when the window goes away (or browser dies, or
  daemon shuts down); close the window when the client disconnects. It counts as a window for idle exit. Never block
  the event loop. Existing commands stay backward compatible.
- Zig client API: aerogel.client function that autostarts the daemon like launch does (including passing
  --browser-wrapper and the existing mismatch error), opens the window, and blocks until the closed event, with a way
  for a signal handler to end it. No standalone fallback needed.
- Daemon browser flags: a `--browser-args <string>` daemon option (same argv syntax as the wrapper; also
  AEROGEL_BROWSER_ARGS; app config files must not set it) appended after aerogel's own browser args, forwarded on
  autostart. 
- Tests and docs/daemon.md. Run `zig build test` and the four cross-builds in CLAUDE.md.

Part 2, bar/:
- md-bar keeps its own server, bridge and watchers, with launchBrowser=false, and serves the page at /md-bar.html
  (so the app_id is its own, expected chrome-localhost__md-bar.html-Default; confirm it for real). It opens the window
  through the new client call with browser_wrapper = md-layer-proxy and browser args "--disable-gpu --in-process-gpu"
  (drop the /bin/sh trick), exits when told the window closed, and SIGTERM still leaves nothing behind.
- The proxy config must live at a stable path (under aerogel's data folder) since the daemon outlives md-bar.
- --standalone keeps today's behaviour only if it costs little code; otherwise drop it.
- Clear error when a daemon is already running without the proxy wrapper.
- Verify in a nested niri with temporary HOME, XDG_DATA_HOME, XDG_RUNTIME_DIR (so the user's daemon and browser are
  never touched): the bar shows at 34px, live updates arrive (switch workspace), a second unrelated daemon app window
  still works, md-bar exit closes only its window. Screenshot it.

Rules: no git commit/push/reset/checkout/stash. Never kill processes you did not start; never change volume,
brightness or the user's windows. Kill everything you started (check for stray `pactl subscribe` and daemons).
Report honestly what was and was not verified.
