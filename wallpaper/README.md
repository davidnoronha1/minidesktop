# md-wallpaper

A [minidesktop](../VISION.md) image viewer that also previews how a picture lands in each wallpaper layout (fill, fit, stretch, center, tile, solid colour) and prints the exact command and autostart line for your setter. It is a web app in aerogel's shared window host, and it never runs a setter, edits a config, or writes a file.

## Usage

```sh
md-wallpaper                    # open the viewer, then "Open folder…"
md-wallpaper ~/Pictures/sky.jpg # open one or more images read-only (also from Thunar)
```

With no image named, a start page offers **Select file…** (one image, straight into the viewer), **Open folder…**, recent folders, and a drop zone: drag a file or a folder from your file manager onto the page. Dropping works on every view, so you can drop while browsing; a dropped folder replaces the library and dropped images open in the viewer.

![Start page](docs/start.png)

- **Open folder…** uses the browser's folder picker (read-only). The folder is remembered; after a restart it reopens by itself if the browser still allows it, otherwise **Reopen** asks again. **Subfolders** includes nested images.
- **Library**: thumbnails load lazily, a few at a time, and are freed when scrolled away, so a folder of thousands stays responsive. Each card shows the dimensions and file size.
- **Viewer**: fit, 100%, zoom (buttons, `+`/`-`, mouse wheel) and drag to pan. `←`/`→` move through the folder, `Esc` goes back.
- **Wallpaper layouts**: the current image in every layout mode, for a resolution and a setter you pick.
  - **Resolution**: "This screen" (CSS screen size × device pixel ratio). It falls back to 1920×1080 if the browser reports no screen size. Common sizes and "Custom…" are also offered.
  - **Setter**: swaybg by default. Also feh, xwallpaper, GNOME (gsettings), hyprpaper, swww and KDE Plasma. Each one's own option names and placement maths are used. Choices are remembered.
  - **Command** (apply now) and **Autostart** (the line for the chosen environment: niri, sway, Hyprland, river, labwc, i3, X11, …) with copy buttons.

### Image paths

A browser never sees absolute paths, so images from a folder, and images picked or dropped one at a time (which have no folder), are assumed to live in `~/Pictures`: a folder named `Wallpapers` gives `$HOME/Pictures/Wallpapers/<file>`, and a folder named `Pictures` gives `$HOME/Pictures/<file>`. The copied command keeps `$HOME` so your shell expands it. The panel says the path is assumed, so copy the file there or edit the path. Images opened from the command line keep their real absolute path.

niri's `spawn-at-startup` runs without a shell, so its snippet wraps a `$HOME` path in `sh -c`.

### Keyboard

| Where | Keys |
|---|---|
| Library | click a card; **Esc** does nothing |
| Viewer | `←` `→` previous/next, `f` fit, `1` 100%, `+` `-` zoom, `w` layouts, `Esc` library |
| Layouts | `1`–`6` pick a mode, `c` copy the command, `←` `→` other image, `Esc` or `b` back to the viewer |

## What it does not do

- Run a setter or edit any config. Commands are printed for you to copy.
- Read the output list or the compositor. Choose the resolution yourself.
- Read absolute paths from folders (see above).

## Build, install and test

```sh
make run      # build, then open the app from this checkout (FILE=image opens that image);
              #   builds the aerogel daemon from ../aerogel; nothing is installed
make          # zig build (the thin launcher) + dist/ (the web bundle)
make test     # JS unit tests in headless Chromium: path rules, quoting, header parsing,
              #   and every command/snippet re-run through /bin/sh and sway/KDL parsing rules
make e2e      # headless Chromium end to end: picker shim, thumbnails, viewer, layouts,
              #   launch-argument path; writes screenshots into docs/
make install  # user install to ~/.local/{bin,share/md-wallpaper,share/applications,share/icons}
make uninstall
```

Both tests use a temporary Chromium profile and never open a window on your screen. The folder picker can't be driven headlessly, so the e2e test replaces it with a shim that fills an Origin Private File System folder.

Build dependencies: Zig 0.17 and Python 3. The launcher needs only the aerogel daemon (`aerogel` on `PATH` or next to it). No system libraries are needed.

## Layout

- `src/main.zig`: thin launcher. Parses the image arguments and calls `aerogel.client.launch` with read-only file requests.
- `aerogel.cfg.json`: the aerogel app manifest (`singleInstance`, no native functions).
- `web/md-wallpaper.js`: views, sources and keys.
- `web/library.js`: folder handles, remembered folders (IndexedDB), launch files.
- `web/thumbs.js`: lazy grid and thumbnail queue.
- `web/viewer.js`: fit, zoom and pan.
- `web/wallpaper.js`: layouts, resolution, setter, commands.
- `web/imageinfo.js`: dimensions from the file header, byte formatting.
- `web/backends.js`: setters, environments, placement maths, quoting and snippets.
- `web/swaybg-math.js`: swaybg's placement maths and shell/KDL quoting.
- `scripts/unit_test.py`, `scripts/e2e_test.py`, `scripts/browser.py`: tests and the headless-Chromium harness.
- `scripts/make_testdata.py`: generates the test images in `testdata/`.

![Wallpaper layouts](docs/wallpaper.png)
