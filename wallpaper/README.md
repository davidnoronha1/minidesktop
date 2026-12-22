# md-wallpaper

A small [minidesktop](../VISION.md) tool for previewing wallpaper modes accurately and copying the exact command and autostart/config snippet for your setup: any Wayland compositor (niri, sway, Hyprland, river, labwc, Wayfire, KDE Plasma …), GNOME, or X11. It never runs a wallpaper setter, kills processes, or modifies your wallpaper, gsettings or compositor config: it only previews and prints.

## Features

- **Session detection**: Wayland vs X11 (`XDG_SESSION_TYPE`, `WAYLAND_DISPLAY`, `DISPLAY`) and the compositor or desktop (`XDG_CURRENT_DESKTOP`/`XDG_SESSION_DESKTOP`/`DESKTOP_SESSION`, `NIRI_SOCKET`, `SWAYSOCK`, `HYPRLAND_INSTANCE_SIGNATURE`, `WAYFIRE_SOCKET`, `I3SOCK`, `KDE_FULL_SESSION` …). Shown as a chip in the header; the **Autostart** menu overrides it.
- **Output discovery that doesn't depend on a compositor CLI**:
  - Wayland: a few-hundred-line pure-Zig Wayland client (no libwayland) binds `wl_output` v4 (names) and `zxdg_output_manager_v1` (logical size and position), and computes the buffer size the way swaybg's `get_buffer_size()` does: `round_half_up(logical × scale/120)` when the compositor has `wp_fractional_scale_manager_v1` + `wp_viewporter`, else `logical × wl_output.scale`.
  - X11: a pure-Zig X11 client over `$DISPLAY` (with `MIT-MAGIC-COOKIE-1` from `$XAUTHORITY` or `~/.Xauthority`) using RandR 1.5 `GetMonitors`; then dlopen'd `libXrandr`; then `xrandr --listmonitors`.
  - Fallbacks: `niri msg --json outputs`, `swaymsg -t get_outputs`, `wlr-randr --json`, then manual width/height/scale.
- **Backends**, each with its real mode mapping and placement math (see the table). Installed ones are found by a PATH lookup only; nothing is ever executed. Modes a backend can't do are greyed out, and each mode card shows the backend's own option name.
- **Persistent-config snippet** per environment, quoted for that file's format: niri `spawn-at-startup` (KDL), sway `output * bg` (sway's tokenizer + `wordexp`) or `exec`, i3 `exec_always`, Hyprland `exec-once` (hyprlang `##`), river `riverctl spawn`, labwc autostart, X11 `~/.xprofile`. GNOME and Plasma persist the setting themselves.
- **Exact previews**: every mode card and the large preview are drawn in the output's real aspect ratio, using the selected backend's math (integer rounding, centring, tile anchoring, fill colour).
- **Lazy thumbnail grid**: opens `~/Pictures/Wallpapers` (if it exists) or `~/Pictures`, skips hidden files and folders, and has a recursive "Subfolders" toggle. Thumbnails are decoded lazily and resized during decode.
- **Format checks**: probes the installed `gdk-pixbuf` loaders and flags formats Chromium can preview but swaybg can't load (e.g. WebP/AVIF/JXL/HEIC).
- **Capability security & Landlock**: images reach the browser only through read-only aerogel file grants (`/_aerogel/file/<token>`). The native module runs in a read-only Landlock sandbox scoped to the chosen folder(s), with no write, subprocess or network access.

### Backend × mode mapping

| Preview mode | swaybg / sway `output bg` | feh | xwallpaper | GNOME `picture-options` | hyprpaper `fit_mode` | swww `--resize` | Plasma `--fill-mode` |
|---|---|---|---|---|---|---|---|
| fill (cover) | `-m fill` | `--bg-fill` | `--zoom` | `zoom` | `cover` | `crop` | `preserveAspectCrop` |
| fit (contain) | `-m fit` | `--bg-max` | `--maximize` | `scaled` | `contain` | `fit` | `preserveAspectFit` |
| stretch | `-m stretch` | `--bg-scale` | `--stretch` | `stretched` | `fill` | `stretch` | `stretch` |
| center | `-m center` | `--bg-center` | `--center` | `centered` | — | `no` | `pad` |
| tile | `-m tile` | `--bg-tile` | `--tile` | `wallpaper` | `tile` | — | — |
| solid colour | `-m solid_color` | — | — | `none` | — | `swww clear` | — |
| background colour | `-c` | `--image-bg` | always black | `primary-color` | always black | `--fill-color` | Plasma's own setting |
| one output | `-o` | all monitors | `--output` (`all`) | all monitors | `monitor =` | `-o` | all desktops |

Where the math differs from swaybg, the preview follows the backend's own code:

- **swaybg**: `background-image.c` `render_background_image()` (float cover/contain, half-pixel centring, tile from the output's top-left).
- **feh**: `src/wallpaper.c` `feh_wm_set_bg_filled()`/`_maxed()`/`_centered()` use C integer division and `>> 1`, so fill crops an integer source window and centring is whole-pixel. `--bg-tile` installs the image as the root pixmap, so X tiles it from the *screen* origin, not the monitor's.
- **xwallpaper**: `main.c` `transform()` is float math equal to swaybg's. With no `--output` it paints one image across the whole X screen (`outputs.c` `get_output()`), so md-wallpaper always passes `--output <name>` or `--output all`.
- **GNOME (mutter)**: `meta-background.c` `get_texture_area()` truncates to ints. `wallpaper` (tile) centres one tile on the whole screen (the bounding box of all monitors) and repeats outward.
- **hyprpaper**: hyprtoolkit `OpenGL.cpp` `coverImage()`/`containImage()` are float aspect fits; `tileImage()` repeats the image at its size in *logical* pixels. The rest is black (`UI.cpp`).
- **swww**: `client/src/imgproc.rs`: `crop` is a centred float crop; `fit` truncates an f32 target size and pads with integer borders (`img_pad()`); `no` pads or crops each axis around the centre.
- **Plasma**: a Qt Quick `Image` in logical pixels; `pad` shows the image at its natural size in logical pixels. `plasma-apply-wallpaperimage` refuses paths that contain `'`.

## Usage

```sh
md-wallpaper                      # browse ~/Pictures/Wallpapers (else ~/Pictures)
md-wallpaper ~/Pictures/Walls     # browse a specific directory
md-wallpaper ~/Pictures/sky.png   # open straight into preview
md-wallpaper --color '#1e1e2e'    # override initial background color
md-wallpaper --detect             # print detected session, backends and outputs as JSON
```

In the preview, the **Command** row has a backend menu and the command that applies the wallpaper now. The **Autostart** row has an environment menu (the detected one is marked) and the line to add to that environment's config. The note below them says how to apply it for the chosen backend, e.g. "`pkill swaybg` first" only for swaybg.

Example output for ``/home/u/Pictures/it's $HOME `café`.png`` on `eDP-1`, fill mode:

```sh
swaybg -o eDP-1 -i '/home/u/Pictures/it'\''s $HOME `café`.png' -m fill -c '#1e1e2e'
```

```kdl
spawn-at-startup "swaybg" "-o" "eDP-1" "-i" "/home/u/Pictures/it's $HOME `café`.png" "-m" "fill" "-c" "#1e1e2e"
```

```
# ~/.config/sway/config (sway passes the path through wordexp)
output eDP-1 bg "/home/u/Pictures/it\\'s\\ \\$$HOME\\ \\`café\\`.png" fill #1e1e2e
```

```sh
gsettings set org.gnome.desktop.background picture-uri "'file:///home/u/Pictures/it%27s%20%24HOME%20%60caf%C3%A9%60.png'"
```

### Keyboard shortcuts (preview)

- `Esc` / `b`: back to grid
- `←` / `→`: previous / next image
- `1`–`6`: switch mode (`fill`, `fit`, `stretch`, `center`, `tile`, `solid_color`), if the backend supports it
- `c`: copy the command

## Build, Install & Test

```sh
make          # builds ReleaseSmall binary + libnative.so + dist/
make test     # Zig unit tests: geometry, quoting, output parsers, recorded Wayland/X11 protocol bytes, session detection, pixbuf, image metadata
make e2e      # headless Chromium E2E: every backend command and config snippet re-parsed by a real /bin/sh and sway/hyprlang/KDL parsing rules; per-backend placement math; layout at several window sizes; screenshots in docs/
make install  # user-level install to ~/.local/{bin,share/md-wallpaper,share/applications,share/icons}
make uninstall
```

The tests only use fixtures and headless Chromium. The E2E test feeds generated commands to `/bin/sh` with `printf` in place of the setter, so no wallpaper setter is ever run.

## Layout

- `src/main.zig`: thin launcher (CLI, discovery, `/_mdwp/*` routes, Landlock config)
- `src/session.zig`: session/compositor detection and PATH-only backend detection
- `src/wayland.zig`: pure-Zig Wayland client (wl_output v4 + xdg-output, swaybg buffer size)
- `src/x11.zig`: pure-Zig X11/RandR `GetMonitors` client, Xauthority parser, libXrandr and `xrandr` fallbacks
- `src/outputs.zig`: discovery order plus `niri`/`swaymsg`/`wlr-randr` JSON parsers
- `src/swaybg.zig`: swaybg geometry math plus shell/KDL quoting (reference implementation and unit tests)
- `src/pixbuf.zig`: `gdk-pixbuf` `loaders.cache` parser
- `native/src/main.zig`: sandboxed native module (`list_images`, `revoke_tokens`)
- `native/src/imgmeta.zig`: pure-Zig image header and format parser
- `web/swaybg-math.js`: swaybg math and shell/KDL quoting
- `web/backends.js`: backends, environments, placement math, commands, snippets and per-format quoting
- `web/`: the rest of the zero-dependency HTML/CSS/ES-module UI (`prefers-color-scheme`)
- `aerogel.cfg.json`: self-contained manifest ready for aerogel's shared daemon mode

![Backend and environment picker](docs/preview-backends.png)
