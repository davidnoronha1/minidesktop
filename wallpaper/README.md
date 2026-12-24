# md-wallpaper

A [minidesktop](../VISION.md) image viewer that also previews how a picture lands in each wallpaper layout (fill, fit, stretch, center, tile, solid colour) and prints the exact command and autostart line for your setter. It is a front-end-only installed web app (a service worker and a manifest; `make run` opens it in an aerogel `app` window). It never runs a setter or edits a config, and the only file it writes is a crop you choose to save.

## Usage

```sh
md-wallpaper                    # open the viewer, then "Open folder…"
md-wallpaper ~/Pictures/sky.jpg # open one or more images read-only (also "Open with" from the file manager)
```

With no image named, a start page offers **Select file…** (one image, straight into the viewer), **Open folder…**, recent folders, and a drop zone: drag a file or a folder from your file manager onto the page. Dropping works on every view, so you can drop while browsing; a dropped folder replaces the library and dropped images open in the viewer.

![Start page](docs/start.png)

- **Open folder…** uses the browser's folder picker (read-only). The folder is remembered; after a restart it reopens by itself if the browser still allows it, otherwise **Reopen** asks again. **Subfolders** includes nested images.
- **Choose folder…** (start page) is the fallback for folders the folder picker refuses, such as `~/Downloads` and the home folder. It reads the folder through the browser's plain file input, read-only, and does not remember it. A dropped folder is read the same way.
- **Library**: thumbnails load lazily, a few at a time, and are freed when scrolled away, so a folder of thousands stays responsive. Each card shows the dimensions and file size.
- **Viewer**: fit, 100%, zoom (buttons, `+`/`-`, mouse wheel) an exact percentage) and drag to pan. **Shift+drag** zooms into the selected region. **Full screen** (`Shift+F`) shows just the image. `←`/`→` move through the folder, `Esc` goes back.
- **Crop to screen** (`c`): frames the part of the image to keep, in your screen's aspect ratio; pan and zoom to choose it. **Use as wallpaper…** saves that part as a new PNG at screen resolution (setters cannot crop by themselves; the original is untouched) and shows its layouts and command. Save it in `~/Pictures`, which the command assumes.
- **TIFF** (`.tif`, `.tiff`): Chromium cannot decode it, so a worker does, with [geotiff.js](web/vendor/geotiff/README.md). It reads the file a block at a time. The viewer fills in a reduced copy band by band; zoomed in, it decodes just the visible region, from the file's overviews if it has them. Without overviews, the first reduced copy means decoding the whole file once, and a file stored as a single compressed strip cannot fill in gradually. Not supported: CCITT fax compression (common in black-and-white scans). The orientation tag and pages after the first are ignored. Your wallpaper setter may not read TIFF; **Crop to screen** saves a PNG.
- **Wallpaper layouts**: the current image in every layout mode, for a resolution and a setter you pick.
  - **Resolution**: "This screen" (CSS screen size × device pixel ratio). It falls back to 1920×1080 if the browser reports no screen size. Common sizes and "Custom…" are also offered.
  - **Setter**: swaybg by default. Also feh, xwallpaper, GNOME (gsettings), hyprpaper, swww and KDE Plasma. Each one's own option names and placement maths are used. Choices are remembered.
  - **Command** (apply now) and **Autostart** (the line for the chosen environment: niri, sway, Hyprland, river, labwc, i3, X11, …) with copy buttons.

### Image paths

A browser never sees absolute paths, so every image is assumed to live in `~/Pictures`: a folder named `Wallpapers` gives `$HOME/Pictures/Wallpapers/<file>`, and a folder named `Pictures` gives `$HOME/Pictures/<file>`. Images picked, dropped or opened with the app (which the browser hands over as file handles, not paths) have no folder, so they use `$HOME/Pictures/<file>`. The copied command keeps `$HOME` so your shell expands it. The panel says the path is assumed, so copy the file there or edit the path.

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
- Read absolute paths from folders or files (see above).

## Build, install and test

```sh
make run FILE=img  # open the app from dist/ in an aerogel app window (FILE opens that image);
                   #   builds the aerogel daemon from ../aerogel; nothing is installed
make          # dist/: the web bundle, with sw.js (the precache list and a hash-named cache)
make test     # JS unit tests in headless Chromium: path rules, quoting, header parsing,
              #   and every command/snippet re-run through /bin/sh and sway/KDL parsing rules
make e2e      # headless Chromium end to end: picker shims, thumbnails, viewer, layouts,
              #   the launchQueue path, the folder fallback, a dropped folder; writes screenshots into docs/
make install  # installs the web app into the shared aerogel profile (headless), then
              #   ~/.local/bin/md-wallpaper, the desktop entry and the icon
make uninstall
```

Tests and `make install` run headless with a temporary Chromium profile, so no window opens on your screen. The folder picker can't be driven headlessly, so the e2e test replaces it with a shim that fills an Origin Private File System folder; the folder fallback is tested with a real `webkitdirectory` input.

Build dependencies: Chromium (tests, install), Python 3 (tests and test images only), and Zig 0.17 for the aerogel submodule (`make run` and `make install` build it from `../aerogel`, or set `AEROGEL=`). The app itself has no compiled code and no server at run time.

## Layout

- `Makefile`: builds `dist/` (including the service worker's asset list), `run`, `install`, `test`, `e2e`.
- [`../pwa`](../pwa), shared with md-pdf: the `run`/`install` targets (`webapp.mk`), the launcher template
  (`launcher.in`), the service worker template (`sw.js`; `make dist` fills in the cache name and asset list)
  and the test harness's DevTools client (`cdp.py`).
- `md-wallpaper.desktop`: the desktop entry.
- `web/manifest.json`: install metadata, `file_handlers` for images, `launch_handler`.
- `src/main.tsx`: views, sources, keys, and the `launchQueue` consumer.
- `src/library.js`: folder handles, remembered folders (IndexedDB), file-input and dropped folders.
- `web/tiff.js`, `web/tiff-worker.js`: TIFF decoding.
- `src/components/`: the Preact views (header, start page, thumbnail grid, viewer, wallpaper panel) and `useZoomPan.ts`. Each component has its styles in the `.module.css` file next to it.
- `@aerogel/ui`, in [`../aerogel/ui`](../aerogel/ui): the shared title bar, buttons, selects, hooks and storage helpers.
- `web/imageinfo.js`: dimensions from the file header, byte formatting.
- `web/backends.js`: setters, environments, placement maths, quoting and snippets.
- `web/swaybg-math.js`: swaybg's placement maths and shell/KDL quoting.
- `scripts/unit_test.py`, `scripts/e2e_test.py`, `scripts/browser.py`: tests and the headless-Chromium harness.
- `scripts/make_testdata.py`: generates the test images in `testdata/`.

![Wallpaper layouts](docs/wallpaper.png)
