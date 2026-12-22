# md-wallpaper

A small [minidesktop](../VISION.md) tool for previewing `swaybg` wallpaper modes accurately and copying the exact `swaybg` command and `niri` config line. It never runs `swaybg`, kills processes, or modifies your compositor config.

## Features

- **Exact `swaybg` math**: mirrors `swaywm/swaybg`'s `render_background_image()` (`background-image.c`) and fractional-scale `get_buffer_size()` (`main.c`) — including odd-size half-pixel offsets in `center`, top-left origin in `tile`, oversized cropping, and background fill color (`-c`, defaulting to `#1e1e2e`).
- **Side-by-side preview**: `fill`, `fit`, `stretch`, `center`, `tile`, and `solid_color`, each rendered in a frame with the exact aspect ratio of the real output, plus a large hero preview.
- **Lazy thumbnail grid**: opens `~/Pictures/Wallpapers` (if it exists) or `~/Pictures` by default, skips hidden files/folders, optional recursive subfolder toggle. Thumbnails load lazily with `IntersectionObserver` + `createImageBitmap` resizing.
- **Output discovery**: reads `niri msg --json outputs` (falling back to `swaymsg -t get_outputs`, `wlr-randr --json`, or manual width/height/scale input). Supports multi-output preview and an "All outputs" toggle (omits `-o`).
- **Format & resolution checks**: probes installed `gdk-pixbuf` loaders at startup and flags formats Chromium can preview but `swaybg` cannot load (e.g. WebP/AVIF/JXL/HEIC). Warns when an image is much smaller than the output.
- **Safe quoting**: POSIX single-quote escaping for shell commands and KDL string escaping for `niri`'s `spawn-at-startup` line, always using absolute paths.
- **Capability security & Landlock**: images reach the browser solely via read-only aerogel file grants (`/_aerogel/file/<token>`); the native module runs inside a read-only Landlock sandbox scoped to the chosen folder(s) with no write, subprocess, or network access.

## Usage

```sh
md-wallpaper                      # browse ~/Pictures/Wallpapers (else ~/Pictures)
md-wallpaper ~/Pictures/Walls     # browse a specific directory
md-wallpaper ~/Pictures/sky.png   # open straight into preview
md-wallpaper --color '#1e1e2e'    # override initial background color
```

To apply a chosen wallpaper immediately:

```sh
pkill swaybg
swaybg -o eDP-1 -i '/abs/path.jpg' -m fill -c '#1e1e2e'
```

And persist it in `~/.config/niri/config.kdl`:

```kdl
spawn-at-startup "swaybg" "-o" "eDP-1" "-i" "/abs/path.jpg" "-m" "fill" "-c" "#1e1e2e"
```

### Keyboard shortcuts (preview)

- `Esc` / `b` — back to grid
- `←` / `→` — previous / next image
- `1`–`6` — switch mode (`fill`, `fit`, `stretch`, `center`, `tile`, `solid_color`)
- `c` — copy one-off command

## Build, Install & Test

```sh
make          # builds ReleaseSmall binary + libnative.so + dist/
make test     # runs Zig unit tests (geometry, quoting, output parsers, pixbuf, image metadata)
make e2e      # runs headless Chromium E2E test and writes screenshots to docs/
make install  # user-level install to ~/.local/{bin,share/md-wallpaper,share/applications,share/icons}
make uninstall
```

## Layout

- `src/main.zig` — thin launcher (CLI, output/loader discovery, `/_mdwp/*` routes, Landlock config)
- `src/swaybg.zig` — `swaybg` geometry math + shell/KDL quoting + unit tests
- `src/outputs.zig` — `niri`, `swaymsg`, and `wlr-randr` JSON parsers + unit tests
- `src/pixbuf.zig` — `gdk-pixbuf` `loaders.cache` parser + unit tests
- `native/src/main.zig` — sandboxed native module (`list_images`, `revoke_tokens`)
- `native/src/imgmeta.zig` — pure-Zig image header dimension & magic-byte format parser + unit tests
- `web/` — zero-dependency HTML/CSS/ES-module UI (`prefers-color-scheme`)
- `aerogel.cfg.json` — self-contained manifest ready for aerogel's shared daemon mode
