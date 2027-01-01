# minidesktop

One browser, a few good native tools, and small glue that makes them act like one desktop.

minidesktop is a set of small, independent desktop tools for a Wayland session on
[niri](https://github.com/YaLTeR/niri). Most of them are replacements for heavier apps (waybar,
zenity, fuzzel, evince, xarchiver, swaybg, swaylock) built as Zig launchers with Preact UIs that
open in a shared, warm Chromium host provided by the [aerogel](https://github.com/davidnoronha1/aerogel)
submodule. A few (archive, wallpaper, lock) are fully native and use no browser at all. It plugs into
tools that are already good, such as Thunar and foot, instead of replacing them.

See [VISION.md](VISION.md) for the design principles and non-goals.

## Tools

| Tool | What it is | Docs |
|---|---|---|
| `md-bar` | waybar replacement: a layer-shell top panel for niri (workspaces, audio, backlight, tray, Bluetooth, system info) | [bar/](bar/README.md) |
| `md-launch` | One input for launching applications, math and web searches | [launch/](launch/README.md) |
| `md-dialog` | zenity-compatible dialogs (question, entry, password, forms, progress, file selection) | [dialog/](dialog/README.md) |
| `md-archive` | 7-Zip-backed FUSE archive mounter opened in Thunar; writable for zip, 7z and tar | [archive/](archive/README.md) |
| `md-pdf` | PDF viewer and annotator built on pdf.js | [pdf/](pdf/README.md) |
| `md-image-viewer` | Image viewer that also previews a picture as a wallpaper in each layout | [image-viewer/](image-viewer/README.md) |
| `md-font` | Font viewer for installed fonts and font files | `font/` |
| `md-chat` | Chat window for an LLM provider configured in `~/.config/md-chat/provider.json` | `chat/` |
| `md-record` | Screen, window or region recording and screenshots | [record/](record/README.md) |
| `md-wallpaper` | Game of Life, flowers or a custom GLSL shader as the wallpaper | [wallpaper/](wallpaper/README.md) |
| `md-lock` | Native Wayland session lock (`ext-session-lock-v1`) with a separate PAM worker | [lock/](lock/README.md) |

## Screenshots

All of the content (applications, files, images, fonts, the PDF and the chat answer) is sample data. `md-archive` has no window of its own: it mounts an archive and opens it in Thunar.

![md-bar](docs/screenshots/bar.png)
`md-bar`, the top panel

| | |
|---|---|
| ![md-launch, listing applications](docs/screenshots/launch.png)<br>`md-launch`, listing applications | ![md-dialog --forms](docs/screenshots/dialog.png)<br>`md-dialog --forms` |
| ![md-pdf with its tools open](docs/screenshots/pdf.png)<br>`md-pdf` with its tools open | ![md-image-viewer, a folder's library](docs/screenshots/image-viewer.png)<br>`md-image-viewer`, a folder's library |
| ![md-image-viewer, wallpaper layouts](docs/screenshots/image-viewer-layouts.png)<br>`md-image-viewer`, wallpaper layouts | ![md-font, opened font files](docs/screenshots/font.png)<br>`md-font`, opened font files |
| ![md-font, one family](docs/screenshots/font-specimen.png)<br>`md-font`, one family | ![md-chat, a streamed answer](docs/screenshots/chat.png)<br>`md-chat`, a streamed answer |
| ![md-record, selecting part of a source](docs/screenshots/record.png)<br>`md-record`, selecting part of a source | ![md-wallpaper's window, editing a shader](docs/screenshots/wallpaper.png)<br>`md-wallpaper`'s window, editing a shader |
| ![md-lock](docs/screenshots/lock.png)<br>`md-lock` |  |

Shared code lives in [`md-shared/`](md-shared/) (Zig modules and UI helpers, see
[CAPABILITIES.md](CAPABILITIES.md)), [`ui/`](ui/README.md) (desktop theme and per-app styles),
[`viewers/`](viewers/) (launcher and install rules shared by the viewers) and [`tests/`](tests/)
(headless Chromium/CDP harness).

## Requirements

- Linux with a Wayland compositor that supports `wlr-layer-shell` (niri is the target)
- [Zig](https://ziglang.org/) 0.17.1 or newer (the Makefiles default to `~/.local/bin/zig`; override with `ZIG=...`)
- [Bun](https://bun.sh/), `make`, `pkg-config`, a C compiler
- Chromium (the browser engine for all tool windows)
- Per tool: `libdbus-1` (bar), `libfuse3` (archive), Cairo, FreeType, xkbcommon and PAM (lock),
  EGL/GLES/GBM (optional GPU wallpaper)

[MANIFEST.md](MANIFEST.md) lists every kernel interface, library, command-line tool and path the
tools depend on, at build time and at run time.

## Build and install

Clone with submodules (`aerogel` and the vendored 7-Zip sources):

```sh
git clone --recurse-submodules https://github.com/davidnoronha1/minidesktop.git
cd minidesktop
```

From the top level:

```sh
make                      # build every tool (Debug)
make PRODUCTION=1         # optimized builds
make test                 # run all tests
make install              # install all tools to ~/.local, with progress shown in an md-dialog window
make install TOOLS=bar    # install only some tools
make uninstall
```

`PREFIX=...` changes the install location (default `~/.local`). Each tool directory also has its
own `make`, `make install`, `make uninstall` and `make test` targets and never touches another
tool's files, so tools can be installed one at a time.

## Repository layout

```
aerogel/       submodule: native host, shared Chromium daemon, md-layer-proxy, @aerogel/ui
md-shared/     shared Zig modules (D-Bus, tray, sysinfo, providers, pickers) and UI helpers
ui/            desktop theme and each app's styles, components and icons
viewers/       shared launcher/install rules for the viewer apps
tests/         headless Chromium/CDP test helpers
archive/ bar/ chat/ dialog/ font/ image-viewer/ launch/ lock/ pdf/ record/ wallpaper/
```

Further notes: [NOTES.md](NOTES.md), [WORKAROUNDS.md](WORKAROUNDS.md), [PLAN.md](PLAN.md).

## License

No license file is included at the top level. Vendored components (pdf.js, geotiff.js, 7-Zip,
the React Bits effects in `ui/bits/`, fonts) keep their own licenses in their directories.
