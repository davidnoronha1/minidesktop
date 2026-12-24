# md-layer-proxy

A small, single-threaded Wayland wire proxy (pure Zig, Linux-only, no
`libwayland`, no libc) that converts selected `xdg_toplevel` windows into
`zwlr_layer_shell_v1` layer surfaces while leaving all other windows and
protocols untouched.

See `../WL_PROXY_DESIGN.md` for the full design. This directory implements
steps 1 and 2 (pass-through with `SCM_RIGHTS` forwarding, and widget
conversion with config file, popups, decorations, synthetic configures, and
`delete_id` tracking). Of the control socket, only resizing exists (`control` below).

## Build and test

Requires Zig 0.17.1 on Linux. Defaults to `ReleaseSmall`, stripped.

```sh
make build      # builds zig-out/bin/md-layer-proxy
make test       # runs zig build test (unit + recorded fixture replay)
make test-live  # runs nested-niri live test scenarios in parallel
make watch      # compile errors as you save; does not update zig-out
make install    # installs to $(PREFIX)/bin/md-layer-proxy (default ~/.local)
make uninstall
```

## Usage

```sh
md-layer-proxy [--config FILE] [--log] -- COMMAND ARGS...
```

- Creates a listening socket `wayland-md-N` (mode `0600`) in
  `$XDG_RUNTIME_DIR`, guarded by an exclusive `flock` on `wayland-md-N.lock`.
- Connects upstream to the original `$WAYLAND_DISPLAY` (absolute paths are
  allowed).
- Forks the proxy loop into a child process and `exec`s `COMMAND` in the
  original process, preserving PID, signals, exit status, and all inherited
  file descriptors (such as aerogel's `--remote-debugging-pipe` on fds 3 and 4).
  The proxy closes all unowned inherited descriptors so the other end sees EOF
  when `COMMAND` exits.
- Exits and removes its socket once `COMMAND` has exited and no client remains.

## Config format

A JSON file, typed by [`src/schema.zig`](src/schema.zig). An unknown field or value is an error,
reported with its line and column; no comments or trailing commas.

```json
{
  "widgets": [
    {
      "app_id": "chrome-iloihpalnoaamidgnejmjbndibbcddll-Default",
      "layer": "top",
      "anchor": ["top", "right"],
      "size": { "width": 360, "height": 260 },
      "margin": { "top": 12, "right": 12 },
      "keyboard": "on_demand"
    }
  ]
}
```

Fields of a widget (only `app_id` is required):

- `app_id`: exact, or a prefix ending in `*`. The first matching widget wins.
- `layer`: `background`, `bottom`, `top` (default) or `overlay`
- `anchor`: any of `top`, `bottom`, `left`, `right` (default `["top", "right"]`)
- `size`: `width` (default `400`) and `height` (default `300`). `0` stretches between opposite
  anchored edges; `0` on an unstretched axis is an error.
- `margin`: `top`, `right`, `bottom`, `left` (default `0`)
- `exclusive`: exclusive zone in pixels (default `0`)
- `keyboard`: `none` (default), `on_demand` or `exclusive`
- `output`: `wl_output` name
- `control`: path of a datagram socket the proxy creates. `HEIGHT KEYBOARD [X Y WIDTH HEIGHT]`
  sets the surface height (never below `size`), whether it takes the keyboard on demand, and a
  rectangle that takes input besides the top `size` rows. The rest lets clicks through.
- `keys`: up to 4 `{ "from": "RRGGBB", "to": "RRGGBBAA" }`. Pixels of exactly `from` are rewritten
  as `to` in the client's shm buffers, for see-through widgets. Frames stay blank until one
  contains a key.

## Dialogs

Beside `widgets`, `dialogs` lists app_id prefixes of windows to keep at one size, so niri and sway
float them as dialogs. The size follows the prefix: `<prefix><width>x<height>`, then nothing or
`-...`. The proxy sends it as both the minimum and the maximum size and drops the window's own
limits. The default is `["chrome-localhost__md-dialog-"]`; `[]` turns this off.

## Behavior notes

- Open widgets as plain app windows (`chromium --app=URL`), not installed PWAs.
  Chromium always draws its own title bar and margin on PWAs. The app ID is
  `chrome-<host>__<path>-<profile>`, so give each widget its own URL path.
- Builds of Chromium without Google API keys show a warning bar above the page.
  Setting `GOOGLE_API_KEY`, `GOOGLE_DEFAULT_CLIENT_ID` and
  `GOOGLE_DEFAULT_CLIENT_SECRET` to any value (e.g. `no`) removes it.
- Widget configures send `xdg_toplevel` states `{activated, tiled_*}`, and
  `xdg_surface.set_window_geometry` is dropped so the configured size is
  authoritative.
- Maximize and fullscreen requests from the client are dropped and answered with
  a synthetic configure carrying the same states and size; matching
  `ack_configure` serials are swallowed.
- `--log` prefixes lines with monotonic `[+<ms>ms]` timestamps and logs
  `xdg_popup` lifecycle, `wl_pointer`/`wl_keyboard` enter/leave/button events,
  dropped `set_window_geometry`, and synthetic configures.

## Protocol references

Opcodes, argument orders, and enum values in `src/wire.zig` are verified against
upstream XML (not vendored):

- `wayland.xml` (wayland 1.26.0)
- `xdg-shell.xml` (wayland-protocols 1.49, v7)
- `xdg-decoration-unstable-v1.xml` (wayland-protocols 1.49, v2)
- `wlr-layer-shell-unstable-v1.xml` (wlroots/wlr-protocols master, v5)
- `wlr-virtual-pointer-unstable-v1.xml` (swaywm/wlr-protocols, v2; used by `tests/vpointer.py`)
