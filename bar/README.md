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
make install    # installs to $(PREFIX)/bin/md-bar (default ~/.local)
make uninstall
```

Environment variables:
- `MD_BAR_PROXY=/path/to/md-layer-proxy` overrides proxy discovery at runtime.
- `MD_BAR_APP_ID=...` overrides the `app_id` rule written to the proxy config (default `chrome-localhost__-Default`).

## Runtime behaviour

- Writes a temporary `md-layer-proxy` widget config (`layer=top anchor=top,left,right size=0x34 exclusive=34 keyboard=none`) into `$XDG_RUNTIME_DIR` and removes it on exit.
- Launches Chromium via `aerogel` through `md-layer-proxy`, with `--disable-gpu --in-process-gpu` to save memory, and a dedicated browser profile at `$XDG_DATA_HOME/aerogel/bar-browser` (or `$HOME/.local/share/aerogel/bar-browser`).
- Serves embedded HTML/JS/CSS assets and shared `ui/` modules (including signals).
- Protects `/_md/state` and `/_md/action` with origin validation and a per-process `X-MD-Token` header.
- Event-driven updates with no polling:
  - niri workspaces and windows via `$NIRI_SOCKET` `EventStream`
  - audio volume/mute/headphone state via `wpctl` and `pactl`, triggered by `pactl subscribe`
  - backlight percentage from `/sys/class/backlight`, triggered by kernel netlink uevents (fallback: `udevadm monitor`)
  - system tray via D-Bus signals (`tray.zig`)
- Coalesces changes and pushes JSON patches containing only the top-level keys that changed.
- Exits cleanly when the bar browser window exits.
