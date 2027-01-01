# md-bar

A waybar replacement for minidesktop: a Zig 0.17.1 host using `aerogel` and
`md-layer-proxy` to display a full-width, 35px-tall top layer-shell panel
rendered with Preact, signals and Radix Themes.

![md-bar with four workspaces, the windows of the current one, and system readouts (sample data).](../docs/screenshots/bar.png)
*md-bar with four workspaces, the windows of the current one, and system readouts (sample data).*

![Hovering the bar's readouts opens the CPU, memory, VRAM, Bluetooth, sound, brightness and battery panels](docs/panels.gif)

## Changing it

`src/main.zig` only opens the window. Everything the page shows or does is one of the
[aerogel capabilities](../aerogel/docs/library.md#5-capabilities) listed there:

| Capability | Channels | Commands |
|---|---|---|
| [`niri`](../md-shared/src/niri/niri.zig) | `workspaces`, `windows` | `focus_workspace`, `focus_window`, `close_window`, `maximize_window`, `overview` |
| [`shortcuts`](src/actions.zig) | | `launcher`, `power_menu` |
| [`session`](src/actions.zig) (power menu only) | | `lock` ([md-lock](../lock/README.md), install separately for Lock), `logout`, `suspend`, `reboot`, `poweroff` |
| [`tray`](../md-shared/src/tray/tray.zig) | `items` | `activate`, `secondary`, `scroll`, `menu`, `menu_close`, `menu_click` |
| [`tab_audio`](src/tab_audio.zig) | | `list`, `volume`, `mute` |
| [`sysinfo`](../md-shared/src/sysinfo/sysinfo.zig) | [below](#system-information) | `Command` in `sysinfo.zig` |

The page calls `call("niri.focus_window", id)` and reads `state.windows` (`src/common.ts`).

In [`ui/bar`](../ui/bar), `bar.tsx` is the bar itself and `panels/` has a file for each popout panel. After a
change, run `make reload`, which installs and restarts only the bar through niri. `md-bar --ui dist`
serves the page from that folder instead of the built-in copy.

To start it with niri: `spawn-at-startup "md-bar" "--ui" "/path/to/minidesktop/bar/dist"`.

Triple-click the time to open Dino Run. Click anywhere on the bar or press Space or ↑ to
start, jump over cacti or retry. Escape or right-click returns to the bar. Triple-click the date
for Rainbow Cat.

![The power menu, Rainbow Cat and Dino Run in the bar](docs/power-and-games.gif)

## Power menu

The power button runs `md-bar --power`. The controls temporarily cover the bar and take keyboard
focus. Escape closes it. Log out, Restart and Shut down require confirmation. To bind it in
Niri, use `Mod+Shift+Q { spawn "md-bar" "--power"; }`.

## Popout panels

One at a time, under the right end of the bar. They are part of the bar's own page and window,
so opening one costs no new window.

| Bar readout | Opens | Panel |
|---|---|---|
| CPU, memory, VRAM | on hover | two minutes of history (live-updated every 500 ms) and the five largest applications (every 1 s) while open |
| CPU | click, again to shrink it back | the same, and below it temperature, fan, boost, and a box per core that fills with its load |
| Tray icon | on hover | the application's own menu (D-Bus `com.canonical.dbusmenu`): checkboxes, icons, submenus; kept up to date while open |
| Bluetooth (with each connected device's battery) | on hover | power, connect, disconnect, pair, forget, scan |
| Tailscale (its logo, dimmed when not connected) | on hover | status, this computer's address, the other devices that are connected |
| Volume | on hover | output and input: volume along its dB curve, mute, default device (scroll: volume, right-click: mute); volume and mute of each application and Chromium tab |
| Brightness | on hover | slider; keyboard backlight level, effect and colour |
| Battery | on hover | health, capacity, power draw, time left, Bluetooth device batteries |

A panel is as tall as its content (scrolling past 520px) and eases to its new size and place as
you move between readouts.

Every panel opens on hover, under its readout, and closes 400 ms after the pointer leaves both
(not while a slider is being dragged), or at once on Esc or a click elsewhere.

The [Aerogel popout helper](../aerogel/docs/desktop.md) reads the strip height from the bridge
and sends the panel measurements back over the same connection.
The proxy grows just this bar's surface. The space
reserved for the bar stays 34px, so tiled windows don't move, and clicks beside the panel go
to the window underneath. A title change would avoid md-bar's part, but Chromium holds title
changes back for 200 ms.

The proxy makes the reserved background color in `@aerogel/ui/widget.css` transparent.
The visible bar and rainbow occupy the first 34 pixels. The last row exposes the reserved color
so the proxy can detect the first painted frame. The bar and its
panels use the shared desktop palette and font in [desktop.css](../ui/desktop.css).

- Nothing a page asks for waits on the system: requests return what has already
  been collected, and newer figures follow.
- Processes are grouped by application (`../md-shared/src/sysinfo/groups.zig`): each belongs to its topmost ancestor
  below a shell, terminal, compositor or supervisor.
- CPU is a share of all threads. Memory per application is proportional (PSS).
- Nothing and CMF earbuds also report left, right and case (`../md-shared/src/sysinfo/vendor/nothing_earbuds.zig`). A part
  they can't currently see shows as "not seen".
- VRAM comes from `nvidia-smi`; without it that readout is hidden. Loading NVIDIA's library
  instead would add about 25 MB to md-bar.
- ASUS keyboard effects and colour are root-only until `sudo make kbd-rules` is run once. The
  keyboard can't be asked which is set, so the panel shows what was last chosen in it.
- Pairing uses a "just works" agent: devices that need a passkey have to be paired elsewhere.
- Chromium's tabs need its [extension](../launch/README.md). It turns down a page's audio and video
  elements; sound a page makes any other way can only be muted. The panel asks for the tabs every
  500 ms while open.
- Also needs `pactl`, `wpctl` and `brightnessctl`.
- When upgrading from the static proxy, install the updated desktop apps, daemon and proxy together.
  Save work before running `aerogel-prod daemon shutdown` once. This closes other daemon windows.

## Build, test, install

Requires Zig 0.17.1 on Linux and `md-layer-proxy` (built with aerogel, from `../aerogel/wlproxy`).
Building also needs the D-Bus development package (`dbus-devel`, `libdbus-1-dev`) and `pkg-config`.

```sh
make build      # builds zig-out/bin/md-bar (ReleaseSmall, stripped)
make test       # runs the unit tests, and the tray and Bluetooth ones on a private D-Bus
make watch      # compile errors as you save; does not update zig-out
make run        # runs ./zig-out/bin/md-bar without touching waybar or user config
make install    # installs md-bar, aerogel-prod and md-layer-proxy (the last two are left by uninstall)
make uninstall
```

Environment variables:
- `MD_BAR_PROXY=/path/to/md-layer-proxy` overrides proxy discovery at runtime.
- `AEROGEL_LAYER_PROXY` sets the proxy for all three desktop apps. The bar-specific override takes precedence.
- `AEROGEL_DAEMON=/path/to/aerogel-prod` overrides the daemon binary used for autostart.

## Runtime behaviour

- `src/main.zig` sets the anchors, 34 px reservation, transparency and popouts.
  Aerogel assigns the route and app ID and registers it before launch. The launcher has its own rule.
- The bar keeps its own HTTP server, bridge and watchers. When it starts the shared browser, its
  memory-saving flags affect all daemon apps and reduce site isolation. When another app starts the
  browser, the bar uses the existing browser flags.
- Exits cleanly when the daemon reports the window closed or on `SIGTERM`/`SIGINT`/`SIGHUP` (disconnecting closes only the bar window). Fails with a clear error if an aerogel daemon is already running without the matching `md-layer-proxy` wrapper.
- aerogel serves the packaged page and lets in only the window it opened.
- niri workspaces and windows come from `$NIRI_SOCKET`'s `EventStream`, the tray and its menus
  from D-Bus signals, and everything else from `sysinfo` (below). Without niri or a session bus,
  those parts stay empty.
- Starts no threads of its own: niri runs on aerogel's loop, and the tray, whose
  applications can be slow to answer, on its worker.
- Exits cleanly when the bar browser window exits.

## System information

A separate Zig module that knows nothing about the bar and can't import from it. A program gives
`System.start` a listener, gets a typed `Event` when something changes, and changes things with a
`Command`.

For pages, `sysinfo.Capability` is an aerogel capability. The page calls `aerogel.call("sysinfo.brightness", 50)`
and follows `new aerogel.Channel("sysinfo.backlight")`.

```sh
zig build sysinfo -- power activity   # print events as JSON lines, watching these topics
                                      # each line typed is a command: {"brightness":50}
```

A command returns nothing: its effect comes back as an event, the same as a change made by any
other program. The `watch` command lists what someone is looking at; figures that change without
an event are kept fresh only for those topics. The page sends it as panels open and close.

The program lends it an event loop (`aerogel.Tasks`): `md-bar` lends the one that serves its
page, so lights and Bluetooth add no thread. Slower work (sound, the batteries, Tailscale, and the
CPU, memory and process figures) runs on that loop's `worker()`, so it doesn't hold up the page.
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
| `usage`: CPU, memory | nothing: the kernel only has counters | `/proc/stat`, `/proc/meminfo` | 2 s (500 ms while watched) |
| `usage`: VRAM | inotify on `/dev/nvidia0` and `/dev/nvidiactl`: programs opening or closing the GPU | `nvidia-smi` | 500 ms while watched, 4 s for 10 s after such a change, else 60 s; never while the GPU is switched off |
| `activity`: history and applications | being watched | `/proc/*`, `nvidia-smi pmon` | live figures every 500 ms and process scan every 1 s while watched, else none |
| `processor`: each core, clocks, temperature, fan | being watched | `/sys/devices/system/cpu`, `/sys/class/hwmon`; each core's load comes from `usage`'s reading of `/proc/stat` | 500 ms while watched, else none |

Some firmware changes the keyboard's light on Fn keys without telling the kernel's LED files, so
a level changed that way shows when the panel is next opened.

On other computers:

- What a computer lacks is null (or an empty list for batteries), and the bar hides it.
- With a backlight per GPU, the one whose screen connector is in use is read and set.
- `pactl` needs PulseAudio 16 or later, or PipeWire with `pipewire-pulse`. `wpctl` is optional.
- VRAM is for NVIDIA only. Earbud parts are for Nothing and CMF only, on RFCOMM channel 15.
