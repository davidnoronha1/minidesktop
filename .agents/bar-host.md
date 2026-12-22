Read /home/david/Projects/minidesktop/.agents/bar-common.md first. You are the HOST agent. Write bar/build.zig,
build.zig.zon, Makefile (build, test, run, install, uninstall; same style as other tools; PREFIX ~/.local),
README.md and src/*.zig except tray.zig (another agent writes src/tray.zig to the API in the contract; until it
exists, build against a stub you keep in src/tray_stub.zig behind a build option, and remove the stub once
the real file builds).

First, spike the biggest risk: a Chromium --app window of size 0x34 (full width), anchor top,left,right,
exclusive 34, through md-layer-proxy in a nested niri. Confirm it really is 34px high.

Host behaviour:
- `md-bar` writes the widget config for md-layer-proxy, launches aerogel.App with options.browser_wrapper =
  "<md-layer-proxy> --config <file> --" and its OWN Chromium profile (<data>/aerogel/bar-browser: set
  app.browser_data_dir before start(), allocator-owned), so a browser already running without the proxy
  can't swallow the window. Find the app_id Chromium really reports and match it. Exit when the browser exits.
  Set GOOGLE_* env as the wlproxy README says if aerogel doesn't already.
- Assets embedded like md-dialog; token check on /_md/*.
- niri: read $NIRI_SOCKET event-stream (JSON lines) for workspaces and windows, on a thread; actions via the
  socket or `niri msg`.
- audio via wpctl (watch changes with `pactl subscribe` if present, else poll ~1s); backlight from
  /sys/class/backlight (poll); spawn fuzzel/wlogout/pavucontrol detached with fixed argv, no shell.
- window icons: app_id -> .desktop Icon= -> theme file -> data: URL, cached.
- Push state only when it changed, coalesced.
- make run must start md-bar without touching waybar or user config. Do not add autostart.
Finish by running it in a nested niri with a screenshot, clicking a workspace button, and confirming updates
arrive. Unit tests for JSON/state code.
