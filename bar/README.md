# md-bar

A waybar replacement for minidesktop: a Zig 0.17.1 host using `aerogel` and
`md-layer-proxy` to display a full-width, 34px-tall top layer-shell panel
rendered with Preact/htm and signals.

## Changing it

`md-bar --ui src/ui` serves the page files (`*.html`, `*.js`, `*.css`) from that folder instead
of the built-in copies and reloads the bar when one is saved: no build or restart. After changing
Zig code or a panel's size, run `make reload`, which installs, restarts the daemon (closing other
aerogel windows) and starts the bar again through niri.

To start it with niri: `spawn-at-startup "md-bar" "--ui" "/path/to/minidesktop/bar/src/ui"`.

## Fonts

Text is Gohu and icons are Siji, both embedded (`src/ui/fonts/`), so no system fonts are needed.

## Popout panels

Small windows under the right end of the bar, one at a time.

| Bar readout | Opens | Panel |
|---|---|---|
| CPU, memory, VRAM | on hover | two minutes of history and the five largest applications |
| Bluetooth (with each connected device's battery) | on click | power, connect, disconnect, pair, forget, scan |
| Volume | on click | output and input: volume, mute, default device (scroll: volume, right-click: mute) |
| Brightness | on click | slider |
| Battery | on click | health, capacity, power draw, time left, Bluetooth device batteries |

Click panels close on Esc, ✕, a click elsewhere or a second click on their readout.

- Nothing a page asks for waits on the system: requests return what background threads have
  already collected, and newer figures follow.
- Processes are grouped by application (`src/groups.zig`): each belongs to its topmost ancestor
  below a shell, terminal, compositor or supervisor.
- CPU is a share of all threads. Memory per application is proportional (PSS).
- Nothing and CMF earbuds also report left, right and case (`src/earbuds.zig`), asked every
  30 s. A part they can't currently see shows as "not seen".
- VRAM comes from `nvidia-smi` (run every 4 s, about 1% of one core); without it that readout
  is hidden. Loading NVIDIA's library instead would add about 25 MB to md-bar.
- Pairing uses a "just works" agent: devices that need a passkey have to be paired elsewhere.
- Also needs `pactl`, `wpctl`, `brightnessctl`, `bluetoothctl`, `busctl` and `gdbus`.
- md-layer-proxy reads its rules when the daemon's browser starts. After updating md-bar, run
  `aerogel-prod daemon shutdown` once, or the panels open as ordinary windows.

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
- Event-driven updates (only the CPU, memory and VRAM totals are sampled: every 2 s, VRAM every 4 s):
  - niri workspaces and windows via `$NIRI_SOCKET` `EventStream`
  - audio devices via `pactl -f json`, triggered by `pactl subscribe`
  - Bluetooth devices via `busctl`, triggered by `gdbus monitor`
  - backlight percentage from `/sys/class/backlight`, triggered by kernel netlink uevents (fallback: `udevadm monitor`)
  - system tray via D-Bus signals (`tray.zig`)
- Coalesces changes and pushes JSON patches containing only the top-level keys that changed.
- Exits cleanly when the bar browser window exits.
