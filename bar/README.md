# md-bar

A waybar replacement for minidesktop: a Zig 0.17.1 host using `aerogel` and
`md-layer-proxy` to display a full-width, 34px-tall top layer-shell panel
rendered with Preact/htm and signals.

## Build, test, install

Requires Zig 0.17.1 on Linux and `md-layer-proxy` (built from `../wlproxy`).

```sh
make build      # builds zig-out/bin/md-bar (ReleaseSmall, stripped)
make test       # runs unit tests (JSON/state/parsers/icons)
make run        # runs ./zig-out/bin/md-bar without touching waybar or user config
make install    # installs md-bar and aerogel-prod (the daemon; left in place by uninstall) to $(PREFIX)/bin
make uninstall
```

Environment variables:
- `MD_BAR_PROXY=/path/to/md-layer-proxy` overrides proxy discovery at runtime.
- `MD_BAR_APP_ID=...` overrides the `app_id` rule written to the proxy config (default `chrome-localhost__md-bar.html-Default`).
- `AEROGEL_DAEMON=/path/to/aerogel-prod` overrides the daemon binary used for autostart.

## Runtime behaviour

- Writes a persistent `md-layer-proxy` widget config (`layer=top anchor=top,left,right size=0x34 exclusive=34 keyboard=none`) to `$XDG_DATA_HOME/aerogel/md-bar/layer-proxy.conf` (or `$HOME/.local/share/aerogel/md-bar/layer-proxy.conf`), since the shared daemon outlives `md-bar`.
- Keeps its own HTTP server, bridge, and watchers (`launchBrowser=false`), serves the bar at `/md-bar.html`, and opens the window in aerogel's shared daemon Chromium via `aerogel.client.openWindow` with `md-layer-proxy` as `--browser-wrapper` and `--browser-args` that drop the GPU, extensions, background networking and extra processes, and turn off site isolation so every app shares one renderer (see `src/proxy_cfg.zig`) (they apply to every app in the daemon).
- Exits cleanly when the daemon reports the window closed or on `SIGTERM`/`SIGINT`/`SIGHUP` (disconnecting closes only the bar window). Fails with a clear error if an aerogel daemon is already running without the matching `md-layer-proxy` wrapper.
- Serves embedded HTML/JS/CSS assets and shared `ui/` modules (including signals).
- Protects `/_md/state` and `/_md/action` with origin validation and a per-process `X-MD-Token` header.
- Event-driven updates with no polling:
  - niri workspaces and windows via `$NIRI_SOCKET` `EventStream`
  - audio volume/mute/headphone state via `wpctl` and `pactl`, triggered by `pactl subscribe`
  - backlight percentage from `/sys/class/backlight`, triggered by kernel netlink uevents (fallback: `udevadm monitor`)
  - system tray via D-Bus signals (`tray.zig`)
- Coalesces changes and pushes JSON patches containing only the top-level keys that changed.
- Exits cleanly when the bar browser window exits.
