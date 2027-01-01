# md-image-viewer

Images fill the viewer with Library and Tools in its toolbar. **Tools** shows navigation, zoom, fullscreen, crop and wallpaper layout controls. Keyboard shortcuts work in both modes.

![The library of a folder of generated sample images.](../docs/screenshots/image-viewer.png)
*The library of a folder of generated sample images.*

![An old map open in md-image-viewer, with Wallpaper layouts in the toolbar.](../docs/screenshots/image-viewer-map.png)

A [minidesktop](../VISION.md) image viewer that also shows how a picture looks as a wallpaper in each layout: fill, fit, stretch, center, tile and solid colour. It opens in the shared Aerogel daemon. It never changes your wallpaper, and the only file it writes is a crop you choose to save.

## Usage

```sh
md-image-viewer                    # open the viewer, then "Open folder…"
md-image-viewer ~/Pictures/sky.jpg # open one or more images read-only (also "Open with" from the file manager)
```

The launcher requests read-only access to the named images. It opens the whole batch in one
window, in argument order. Folder access comes from the browser picker.

With no image named, a start page offers **Select file…** (one image, straight into the viewer), **Open folder…**, recent folders, and a drop zone: drag a file or a folder from your file manager onto the page. Dropping works on every view, so you can drop while browsing; a dropped folder replaces the library and dropped images open in the viewer.

![Start page](docs/start.png)

- **Open folder…** uses the browser's folder picker (read-only). The folder is remembered: the start page and the **Recent** menu open it again, after asking for permission if the browser wants that. **Subfolders** includes nested images.
- **Choose folder…** (start page) is the fallback for folders the folder picker refuses, such as `~/Downloads` and the home folder. It reads the folder through the browser's plain file input, read-only, and does not remember it. A dropped folder is read the same way.
- **Library**: thumbnails load lazily, a few at a time, and are freed when scrolled away, so a folder of thousands stays responsive. Each card shows the dimensions and file size.
- **Viewer**: fit, 100%, zoom (buttons, `+`/`-`, mouse wheel) an exact percentage) and drag to pan. **Shift+drag** zooms into the selected region. **Full screen** (`Shift+F`) shows just the image. `←`/`→` move through the folder, `Esc` goes back.
- **Crop to screen** (`c`): frames the part of the image to keep, in your screen's aspect ratio; pan and zoom to choose it. **Save crop…** saves that part as a new PNG at screen resolution (the original is untouched) and shows its layouts.
- **TIFF** (`.tif`, `.tiff`): Chromium cannot decode it, so a worker does, with [geotiff.js](web/vendor/geotiff/README.md). It reads the file a block at a time. The viewer fills in a reduced copy band by band; zoomed in, it decodes just the visible region, from the file's overviews if it has them. Without overviews, the first reduced copy means decoding the whole file once, and a file stored as a single compressed strip cannot fill in gradually. Not supported: CCITT fax compression (common in black-and-white scans). The orientation tag and pages after the first are ignored.
- **Wallpaper layouts** (`w`): the current image in every layout, large in the one you pick, with a background colour for the parts the image leaves empty. **Resolution** is this screen's (CSS screen size × device pixel ratio) unless you pick a common size or "Custom…". Resolution and colour are remembered.

### Keyboard

| Where | Keys |
|---|---|
| Library | click a card; **Esc** does nothing |
| Viewer | `←` `→` previous/next, `f` fit, `1` 100%, `+` `-` zoom, `w` layouts, `Esc` library |
| Layouts | `1`–`6` pick a layout, `←` `→` other image, `Esc` or `b` back to the viewer |

## Build, install and test

From the repository root, run `bun install` once. To work from this directory:

```sh
make build            # assemble dist/
make run FILE=img     # open from the checkout in the shared daemon
make test             # browser unit tests and real daemon file-grant tests
make e2e              # browser picker, viewer and layout tests, with screenshots in docs/
make install          # assets, launcher, desktop entry and shared Aerogel binaries
make uninstall
```

Installation defaults to `~/.local`. Use `PREFIX` for another destination or `ZIG` to select the
compiler.

## Layout

- [Shared viewer launcher and install targets](../viewers)
- `md-image-viewer.desktop`. Desktop entry and image MIME types.
- `aerogel.cfg.json`. Daemon app ID and HTTP policy.
- `src/main.tsx`. Mounts the viewer and opens launch files.
- `src/state.ts`: what is shown (signals): the source, its images, the current one and the view. `src/open.ts`: everything that opens an image or a folder. `src/output.ts`: the screen size and background the layouts are drawn for.
- `src/library.js`: folder handles, remembered folders (IndexedDB), file-input and dropped folders.
- `web/tiff.js`, `web/tiff-worker.js`: TIFF decoding.
- [`ui/image-viewer/`](../ui/image-viewer/). The viewer's components and their styles. `ViewerBar` is the viewer's toolbar and `Previews` draws the layouts.
- `@aerogel/ui`, in [`../aerogel/ui`](../aerogel/ui): the shared theme, title bar, start card, hooks and storage helpers. Everything else on the page is [Radix Themes](https://www.radix-ui.com/themes).
- `web/imageinfo.js`: dimensions from the file header, byte formatting.
- `web/layouts.js`: where each layout puts an image, and drawing it.
- `scripts/unit_test.py`, `scripts/e2e_test.py`, `scripts/browser.py`: tests and the headless-Chromium harness.
- `scripts/make_testdata.py`: generates the test images in `testdata/`.

![Wallpaper layouts](docs/wallpaper.png)
