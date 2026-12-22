# md-layer-proxy: design

**Status:** 2026-12-22. Steps 1 and 2 of the plan, plus popups, decorations and keyboard focus, work in a
nested niri (`wlproxy/`). The control socket is not started. aerogel has the two hooks this needs
(`--browser-wrapper` and `windowIdentity`). [What is verified](#what-is-verified-and-what-is-not)
separates checked facts from assumptions.

## Problem

We want rich widgets (media, notification history, dashboards) built with aerogel and shown as
real desktop panels: anchored to a screen edge, present on every workspace, above other windows.

On Wayland that is what `zwlr_layer_shell_v1` is for, but Chromium only creates normal windows
(`xdg_toplevel`). niri window rules can float, place and round such a window, but it still
belongs to one workspace.

## Idea

A small proxy sits between Chromium and niri. It forwards everything unchanged, except that
windows on a widget list are turned into layer surfaces.

```
Chromium  <-- wayland-md-0 -->  md-layer-proxy  <-- wayland-1 -->  niri
                                      ^
                                      | control socket (placement)
                                   md-bar
```

Chromium believes it has a normal window. niri believes it has a normal panel.

### Goals

- No Chromium patch and no `LD_PRELOAD`.
- Ordinary windows on the same connection behave exactly as without the proxy.
- No pixel copies: buffers are file descriptors, which are passed on.
- Unknown protocols pass through without the proxy having to understand them.

### Non-goals

- Turning arbitrary apps into panels. Only aerogel widgets are targeted.
- X11, or compositors without `zwlr_layer_shell_v1`.
- Making Chromium pages transparent (see [Open questions](#open-questions)).

## Choosing which windows to convert

The match key is the Wayland `app_id`. aerogel's daemon notes (`aerogel/docs/daemon.md`) record:

| Opened with | `app_id` | Usable |
|---|---|---|
| `PWA.launch` (`"pwa": true`) | `chrome-<32-char-id>-Default`, unique and stable | yes |
| `Target.createTarget` | `chromium` for every window | no |

**So every widget must be a `"pwa": true` app in standalone display mode.** A PWA launched without
`PWA.changeAppUserSettings(displayMode: standalone)` also reports `chromium`. Titles are not a safe fallback: they can change,
and may arrive after the decision has to be made.

## Translation

### Object IDs: reuse, don't renumber

Wayland clients number their objects, and the server expects new IDs without gaps. A proxy that
adds or drops objects would normally have to renumber every ID in every message, which needs a
signature table for every protocol.

This can be avoided. A normal window uses two IDs and a layer surface also needs two, so each
widget reuses its own:

| Client's ID | Client thinks it is | niri sees |
|---|---|---|
| `A` | `xdg_surface` | a `zwlr_layer_shell_v1` binding private to this widget |
| `B` | `xdg_toplevel` | the `zwlr_layer_surface_v1` |

Both sides therefore use the same numbers all the time. The proxy only tracks the few object
types it rewrites, and forgets an ID when niri sends `wl_display.delete_id`.

Binding needs the layer-shell global's name and the client's `wl_registry` ID. The proxy sees
both pass by.

### Creating a window

The client creates `A` and `B` before sending `set_app_id`, and that choice can't be undone
later. So the proxy pauses that connection's requests from `get_xdg_surface` onwards, keeping
bytes and file descriptors in order, until the first of these:

| Event | Decision |
|---|---|
| `set_app_id` on the list | widget |
| `set_app_id` not on the list | normal window |
| `get_popup` on that `xdg_surface` | normal popup |
| first commit of that surface | normal window |
| `wl_display.sync`, or a 100 ms timeout | normal window (prevents a deadlock) |

A normal window's held messages are released unchanged. For a widget, the proxy sends:

```
wl_registry.bind(layer_shell_name, "zwlr_layer_shell_v1", version, A)
A.get_layer_surface(B, wl_surface, output or null, layer, "md-widget")
B.set_size / set_anchor / set_margin / set_exclusive_zone / set_keyboard_interactivity
```

It then replays the remaining held messages through the rules below.

### Requests (Chromium to niri)

| Chromium sends | Proxy sends |
|---|---|
| `xdg_surface.ack_configure(serial)` | `layer_surface.ack_configure(serial)` |
| `xdg_surface.set_window_geometry(w, h)` | dropped: the configured size is authoritative (forwarding it makes the two sides resize each other forever) |
| `xdg_surface.get_popup(id, parent = A, pos)` | the same with a null parent, then `B.get_popup(id)` |
| `xdg_toplevel.destroy` | `layer_surface.destroy` |
| `xdg_surface.destroy` | `layer_shell.destroy` (needs version 3; niri offers 5) |
| `set_title`, `move`, `resize`, min/max size, minimise | dropped |
| maximise, fullscreen | dropped, answered with a repeat of the last configure |
| another window's `set_parent(B)` | `set_parent(null)` |
| nested popups (parent is a popup) | unchanged |

A repeated configure needs a serial that niri never issued. The proxy remembers it and swallows
the matching `ack_configure`.

### Events (niri to Chromium)

| niri sends | Chromium receives |
|---|---|
| `layer_surface.configure(serial, w, h)` | `xdg_toplevel.configure(w, h, states)`, then `xdg_surface.configure(serial)` |
| `layer_surface.closed` | `xdg_toplevel.close` |

`states` contains `activated` and `fullscreen`. Tested with Chromium 159:

| States sent | Result for a 360x260 widget |
|---|---|
| all four `tiled_*` | title bar with menu and close button, 10 px margin, never narrower than 500 px |
| `fullscreen` | page only: no title bar, no margin, exactly 360x260 |

Known side effects of `fullscreen`: Chromium shows its "To exit full screen" bubble for a few seconds
when the widget opens, and the page sees `display-mode: fullscreen`.

Other ways to remove the title bar, tested with the same widget:

| Approach | Result |
|---|---|
| `browser.custom_chrome_frame = false` (system title bar) | works for ordinary windows; PWA windows ignore it |
| `display_override: window-controls-overlay` | ignored until switched on per app |
| the same with `DesktopPWAsWindowControlsOverlayWithNoToggle` enabled | page fills the window, but Chromium still draws an address, menu and close button in the corner, and the 10 px margin stays |
| `display_override: borderless` or `unframed` | ignored; Chromium limits it to Isolated Web Apps |

So `fullscreen` stays. `--kiosk` would hide the bubble but, from Chromium's source as summarised by web
search, applies to the whole browser (untested).

### Window decorations

`zxdg_decoration_manager_v1.get_toplevel_decoration(D, B)` would be a protocol error, because `B`
is no longer a toplevel. Dropping it would leave a gap at ID `D`.

The proxy instead creates a harmless `wl_region` with ID `D` through the client's own
`wl_compositor`, and answers with "server-side decorations". `destroy` maps to the region's
`destroy`; `set_mode` and `unset_mode` are dropped.

Any other request that takes an `xdg_surface` or `xdg_toplevel` needs the same check. Of the
globals niri offers today, decoration is the only extension I know of that does. New globals must
be reviewed when niri or Chromium is updated.

## File descriptors

Descriptors travel beside the byte stream (`SCM_RIGHTS`), and receivers consume them in order.
The proxy never needs to know which message owns one, as long as it:

- forwards descriptors in order, no later than the bytes they arrived with;
- never drops or invents a message that carries one (none of the rewritten ones do);
- closes its own copies after sending;
- uses a control buffer large enough that descriptors are never truncated.

## Placement and control

Defaults are per widget:

```
app_id     chrome-<id>-Default
layer      background | bottom | top | overlay
anchor     any of top, bottom, left, right
size       width x height (0 = stretch between two anchored edges)
margin     top right bottom left
exclusive  pixels to reserve, 0 for none
keyboard   none | on-demand | exclusive
output     name, or unset for the compositor's choice
```

`keyboard` defaults to `none`. Widgets with text fields need `on-demand`.

md-bar must be able to open a widget under a button, so it can override placement through a Unix
socket in `$XDG_RUNTIME_DIR` (mode 0600), before launching a widget or while it is open:

```
place chrome-<id>-Default anchor=top,right margin=4,8,0,0 size=400x600
```

Live changes are sent as layer-surface requests followed by a surface commit. That commit could
also apply state Chromium has queued but not committed, so the proxy should wait for Chromium's
next commit, and force one only after a short timeout.

## Process and launching

- Zig, single-threaded, `poll` loop, no libwayland. Same approach as `wallpaper/src/wayland.zig`.
- One upstream connection per client connection.
- Bounded queues. When one side is slow, the proxy stops reading from the other.
- It belongs in minidesktop, not aerogel: it is Linux-only and aerogel must stay portable.

aerogel's daemon starts one Chromium for all apps, so `WAYLAND_DISPLAY` has to be set when *that
process* starts. Setting it on a later widget launch does nothing.

The simplest launcher is a wrapper used as the browser path: it starts the proxy, sets
`WAYLAND_DISPLAY`, then `exec`s Chromium. It must preserve the inherited descriptors, because
aerogel talks to Chromium over `--remote-debugging-pipe`. `aerogel daemon`
already has a `--browser <path>` option, but daemons started by a launcher don't get it, so
aerogel needs a small generic hook: a command to run the browser through.

## Failure behaviour

| Failure | Result |
|---|---|
| Proxy crashes | Chromium loses its display: **every aerogel window closes**, including ordinary ones |
| niri lacks layer shell | widgets open as normal windows |
| Unknown `app_id` | normal window |
| Malformed message | that connection is closed; others continue |
| Missed rewrite | niri raises a protocol error and disconnects Chromium |

The first row is the main risk. If it proves a problem, widgets can use a second Chromium with its
own profile, at the cost of that browser's memory.

One side effect: niri will probably report the proxy's PID for these windows, not Chromium's.

## Alternatives considered

| Option | Why not |
|---|---|
| niri rules plus the bar moving windows over IPC | no proxy needed and fine for click-away popups, but widgets may jump on workspace changes and don't sit above fullscreen windows |
| `LD_PRELOAD` shim | only works if Chromium loads a shared libwayland, and `ldd` showed no link to one |
| Patching Chromium | far too expensive to maintain |
| Headless Chromium drawn into a native surface | copies every frame; input, IME and popups must be rebuilt |

## Plan

1. **Pass-through.** Chromium runs through the proxy with video, clipboard, drag and drop, and
   resizing all working. This tests descriptors and back-pressure alone.
2. **One hardcoded widget** in a corner. Stop here and reassess if Chromium rejects the
   configure sequence or draws unwanted borders.
3. **Popups, decorations, keyboard focus and closing.**
4. **Widget list, control socket and aerogel launch.**

**Tests:** replay recorded byte streams through the translator and compare the output, including
messages split at every byte and descriptors arriving early. Run live tests in a nested niri, so
a protocol error can't take down real windows.

**Measure:** proxy memory, plus input latency and frame pacing with and without it.

## What is verified and what is not

Checked on this machine (niri 26.04, Chromium 159):

- niri offers `zwlr_layer_shell_v1` version 5, `xdg_wm_base` 7 and `zxdg_decoration_manager_v1` 1.
- A PWA window with an `app_id` of the form `chrome-<id>-Default` was open in niri.
- `ldd` on the Chromium binaries lists no libwayland. It could still be loaded at runtime.
- aerogel spawns one Chromium per daemon, using `--remote-debugging-pipe`.

- Chromium sends `set_app_id` before the first commit, with no `sync` in between (logged with
  `WAYLAND_DEBUG=1`). The whole approach depends on this. The order is `get_xdg_surface`,
  `get_toplevel`, `get_toplevel_decoration`, `set_app_id`, `set_title`, size limits, `set_mode`,
  `commit`. The decoration request comes *before* the app ID, so it must be held too.
- niri accepts one layer-shell binding per widget. The widget is listed by `niri msg layers`, not by
  `niri msg windows`, and stays when the workspace changes.
- Real pointer clicks, typing with `keyboard=on-demand`, and dropdowns work. With `keyboard=none` the
  widget never gets the keyboard.
- Chromium asks for client-side decorations (`set_mode(1)`).
- One Chromium process opens two Wayland connections; only one creates the window.

Not tested:

- How to suppress the full-screen bubble.
- What happens when Chromium itself asks to leave full screen. The reply is unit tested, but Esc, F11
  and `exitFullscreen()` sent over CDP never triggered the request.
- Message names and versions above were written from knowledge of the protocols and must be
  checked against the XML files during implementation.

## Open questions

1. **Transparency.** Can a PWA window have a transparent background? If not, niri layer rules may
   still give rounded corners, but not see-through panels.
2. **Background widgets.** Does Chromium throttle a widget that never has keyboard focus?
3. **Fractional scaling.** Expected to pass through, but untested.
4. **Show and hide.** Is closing and relaunching fast enough, or should the proxy unmap and remap
   the surface?
