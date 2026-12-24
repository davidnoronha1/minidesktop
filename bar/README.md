# md-bar

A waybar replacement for minidesktop: a Zig 0.17.1 host using `aerogel` and
`md-layer-proxy` to display a full-width, 34px-tall top layer-shell panel
rendered with Preact, signals and Radix Themes.

## Changing it

`md-bar --ui dist` serves the page from that folder instead of the built-in copy and reloads the bar
when it changes, so `bunx vite build` is enough to see a change to `src/ui`: `bar.tsx` is the bar
itself, `panels/` has a file for each popout panel. After changing
Zig code, run `make reload`, which installs, restarts the daemon (closing other
aerogel windows) and starts the bar again through niri.

To start it with niri: `spawn-at-startup "md-bar" "--ui" "/path/to/minidesktop/bar/dist"`.

## Popout panels

One at a time, under the right end of the bar. They are part of the bar's own page and window,
so opening one costs no new window.

| Bar readout | Opens | Panel |
|---|---|---|
| CPU, memory, VRAM | on hover | two minutes of history and the five largest applications, sent every 2 s while open |
| Tray icon | on hover | the application's own menu (D-Bus `com.canonical.dbusmenu`): checkboxes, icons, submenus; kept up to date while open |
| Bluetooth (with each connected device's battery) | on hover | power, connect, disconnect, pair, forget, scan |
| Tailscale (its logo, dimmed when not connected) | on hover | status, this computer's address, the other devices that are connected |
| Volume | on hover | output and input: volume along its dB curve, mute, default device (scroll: volume, right-click: mute) |
| Brightness | on hover | slider; keyboard backlight level, effect and colour |
| Battery | on hover | health, capacity, power draw, time left, Bluetooth device batteries |

A panel is as tall as its content (scrolling past 520px) and eases to its new size and place as
you move between readouts.

Every panel opens on hover, under its readout, and closes 400 ms after the pointer leaves both
(not while a slider is being dragged), or at once on Esc or a click elsewhere.

To show a panel the page posts its size to md-bar, which sends it to md-layer-proxy's control
socket (`$XDG_RUNTIME_DIR/md-bar-layer.sock`). The proxy grows the bar's surface; the space
reserved for the bar stays 34px, so tiled windows don't move, and clicks beside the panel go
to the window underneath. A title change would avoid md-bar's part, but Chromium holds title
changes back for 200 ms.

Chromium windows aren't transparent, so `page.css` paints in two key colours that the proxy
rewrites: nothing, and the panel background, solid unless `background_alpha` is lowered (see `src/proxy_cfg.zig`).

- Nothing a page asks for waits on the system: requests return what has already
  been collected, and newer figures follow.
- Processes are grouped by application (`src/sysinfo/groups.zig`): each belongs to its topmost ancestor
  below a shell, terminal, compositor or supervisor.
- CPU is a share of all threads. Memory per application is proportional (PSS).
- Nothing and CMF earbuds also report left, right and case (`src/sysinfo/vendor/nothing_earbuds.zig`). A part
  they can't currently see shows as "not seen".
- VRAM comes from `nvidia-smi`; without it that readout is hidden. Loading NVIDIA's library
  instead would add about 25 MB to md-bar.
- ASUS keyboard effects and colour are root-only until `sudo make kbd-rules` is run once. The
  keyboard can't be asked which is set, so the panel shows what was last chosen in it.
- Pairing uses a "just works" agent: devices that need a passkey have to be paired elsewhere.
- Also needs `pactl`, `wpctl` and `brightnessctl`.
- md-layer-proxy and its rules are loaded when the daemon's browser starts. After updating, run
  `aerogel-prod daemon shutdown` once. An older md-layer-proxy rejects the rules, so update both
  (`make install` does).

## Build, test, install

Requires Zig 0.17.1 on Linux and `md-layer-proxy` (built from `../wlproxy`).
Building also needs the D-Bus development package (`dbus-devel`, `libdbus-1-dev`) and `pkg-config`.

```sh
make build      # builds zig-out/bin/md-bar (ReleaseSmall, stripped)
make test       # runs unit tests (JSON/state/parsers/icons)
make watch      # compile errors as you save; does not update zig-out
make run        # runs ./zig-out/bin/md-bar without touching waybar or user config
make install    # installs md-bar, aerogel-prod and md-layer-proxy (the last two are left by uninstall)
make uninstall
```

Environment variables:
- `MD_BAR_PROXY=/path/to/md-layer-proxy` overrides proxy discovery at runtime.
- `MD_BAR_APP_ID=...` overrides the `app_id` rule written to the proxy config (default `chrome-localhost__md-bar.html-Default`).
- `AEROGEL_DAEMON=/path/to/aerogel-prod` overrides the daemon binary used for autostart.

## Runtime behaviour

- Writes a persistent `md-layer-proxy` widget config (JSON, built from the types in `../wlproxy/src/schema.zig`: a 34px top bar with a control socket and two key colours) to `$XDG_DATA_HOME/aerogel/md-bar/layer-proxy.json` (or `$HOME/.local/share/aerogel/md-bar/layer-proxy.json`), since the shared daemon outlives `md-bar`.
- Keeps its own HTTP server, bridge, and watchers (`launchBrowser=false`), serves the bar at `/md-bar.html`, and opens the window in aerogel's shared daemon Chromium via `aerogel.client.openWindow` with `md-layer-proxy` as `--browser-wrapper` and `--browser-args` that drop the GPU, extensions, background networking and extra processes, and turn off site isolation so every app shares one renderer (see `src/proxy_cfg.zig`) (they apply to every app in the daemon).
- Exits cleanly when the daemon reports the window closed or on `SIGTERM`/`SIGINT`/`SIGHUP` (disconnecting closes only the bar window). Fails with a clear error if an aerogel daemon is already running without the matching `md-layer-proxy` wrapper.
- Serves embedded HTML/JS/CSS assets and signals from `@aerogel/ui`.
- Protects `/_md/state` and `/_md/action` with origin validation and a per-process `X-MD-Token` header.
- niri workspaces and windows come from `$NIRI_SOCKET`'s `EventStream`, the tray and its menus
  from D-Bus signals (`src/tray/`), and everything else from `sysinfo` (below).
- Starts no threads of its own: niri, the live reload and pushing changes run on aerogel's loop,
  and the tray, whose applications can be slow to answer, on its worker.
- Coalesces changes and pushes JSON patches containing only the top-level keys that changed.
- Exits cleanly when the bar browser window exits.

## System information (`src/sysinfo/`)

A separate Zig module that knows nothing about the bar and can't import from it. A program gives
`System.start` a listener, gets a typed `Event` when something changes, and changes things with a
`Command`. `md-bar` only turns events into page state and passes the page's commands on
(`onSystemEvent` and the `system` action in `src/main.zig`).

```sh
zig build sysinfo -- power activity   # print events as JSON lines, watching these topics
                                      # each line typed is a command: {"brightness":50}
```

A command returns nothing: its effect comes back as an event, the same as a change made by any
other program. The `watch` command lists what someone is looking at; figures that change without
an event are kept fresh only for those topics. The page sends it as panels open and close.

The program lends it an event loop (`aerogel.Tasks`): `md-bar` lends the one that serves its
page, so sound, lights and Bluetooth add no thread. Slower work (the batteries, Tailscale, and the
CPU, memory and process figures) runs on that loop's `worker()`, so it delays nothing.
`sources.zig` puts each source on one of the two. What only some hardware has is in
`vendor/`: Nothing and CMF earbuds, ASUS keyboard effects and NVIDIA GPUs.

| Topic | Woken by | Then reads | Timer |
|---|---|---|---|
| `audio` | `pactl subscribe` | `pactl -f json list` | none; without a server, waits for its socket to appear (every 5 s if `PULSE_SERVER` is set) |
| `backlight` | kernel uevent | `/sys/class/backlight` | none |
| `keyboard` | inotify on its `brightness` file, being watched | `/sys/class/leds/*kbd_backlight` | none |
| `power` | kernel uevent (charger, battery), read again 1.5 s later because the first figures can be old | `/sys/class/power_supply` | 5 s while watched, for the power draw; else after 60 s of silence, for firmware that doesn't report |
| `bluetooth` | BlueZ's D-Bus signals | BlueZ's objects, over D-Bus | none; 5 s to connect again if D-Bus goes away |
| `tailscale` | tailscaled's change notifications, being watched | tailscaled's status, over its local socket (about 1 ms) | none; while it isn't running, waits for its socket to appear |
| earbud parts | connecting, a new BlueZ battery figure, being watched | the earbuds, over RFCOMM | 5 min while connected; after a failure, 30 s up to three times |
| `usage`: CPU, memory | nothing: the kernel only has counters | `/proc/stat`, `/proc/meminfo` | 2 s |
| `usage`: VRAM | inotify on `/dev/nvidia0` and `/dev/nvidiactl`: programs opening or closing the GPU | `nvidia-smi` | 4 s for 10 s after such a change or while watched, else 60 s; never while the GPU is switched off |
| `activity`: history and applications | being watched | `/proc/*`, `nvidia-smi pmon` | 2 s while watched, else none |

Some firmware changes the keyboard's light on Fn keys without telling the kernel's LED files, so
a level changed that way shows when the panel is next opened.

On other computers:

- What a computer lacks is null (or an empty list for batteries), and the bar hides it.
- With a backlight per GPU, the one whose screen connector is in use is read and set.
- `pactl` needs PulseAudio 16 or later, or PipeWire with `pipewire-pulse`. `wpctl` is optional.
- VRAM is for NVIDIA only. Earbud parts are for Nothing and CMF only, on RFCOMM channel 15.
