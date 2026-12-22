# md-layer-proxy

A small, single-threaded Wayland wire proxy (pure Zig, Linux-only, no
`libwayland`, no libc) that converts selected `xdg_toplevel` windows into
`zwlr_layer_shell_v1` layer surfaces while leaving all other windows and
protocols untouched.

See `../WL_PROXY_DESIGN.md` for the full design. This directory implements
steps 1 and 2 (pass-through with `SCM_RIGHTS` forwarding, and widget
conversion with config file, popups, decorations, synthetic configures, and
`delete_id` tracking). Of the control socket, only resizing exists (`control=` below).

## Build and test

Requires Zig 0.17.1 on Linux. Defaults to `ReleaseSmall`, stripped.

```sh
make build      # builds zig-out/bin/md-layer-proxy
make test       # runs zig build test (unit + recorded fixture replay)
make test-live  # runs nested-niri live test scenarios in parallel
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

One widget per line (`#` comments and blank lines ignored). `APP_ID` may end in
`*` for a prefix match:

```text
chrome-iloihpalnoaamidgnejmjbndibbcddll-Default layer=top anchor=top,right size=360x260 margin=12,12,0,0 exclusive=0 keyboard=on-demand
```

Supported keys:

- `layer=background|bottom|top|overlay` (default `top`)
- `anchor=top,bottom,left,right` (comma-separated, default `top,right`)
- `size=WxH` (`0` stretches between opposite anchored edges; `0` on an unstretched axis is a config error, default `400x300`)
- `margin=T,R,B,L` (default `0,0,0,0`)
- `exclusive=N` (default `0`)
- `keyboard=none|on-demand|exclusive` (default `none`)
- `output=NAME` (optional `wl_output` name)
- `control=PATH` (optional): a datagram socket the proxy creates. `HEIGHT KEYBOARD [X Y WIDTH HEIGHT]`
  sets the surface height (never below `size`), whether it takes the keyboard on demand, and a
  rectangle that takes input besides the top `size` rows. The rest lets clicks through.
- `key=RRGGBB:RRGGBBAA` (optional, up to 4): rewrite pixels of exactly the first colour as the
  second, in the client's shm buffers, for see-through widgets. Frames stay blank until one
  contains a key.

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
