# minidesktop

**A fast, good-looking Linux desktop made of small tools you can read, theme and change in an afternoon.**

You already run a browser that renders text, images, PDFs and video better than most desktop apps.
minidesktop uses it. The launcher, the bar, the PDF viewer, the dialogs and the viewers are web
pages with a little native Zig behind them, so they look the same, open in about 100 ms, and are as
easy to restyle as a web page. They all share one warm Chromium, so a new window costs little.

Everything else stays native and small: the lock screen, the wallpaper and the archive mounter don't
use a browser at all. Good tools you already have, such as Thunar and foot, stay in the picture.

![md-bar](docs/screenshots/bar.png)

<p align="center">
  <img src="docs/screenshots/launch.png" alt="md-launch listing applications" width="49%" />
  <img src="docs/screenshots/pdf-wikipedia.png" alt="md-pdf reading a Wikipedia article" width="49%" />
</p>
<p align="center">
  <img src="docs/screenshots/image-viewer-map.png" alt="md-image-viewer showing an old map" width="32%" />
  <img src="docs/screenshots/font-characters.png" alt="md-font browsing a font's characters" width="32%" />
  <img src="docs/screenshots/record-window.png" alt="md-record ready to record the screen" width="32%" />
</p>

Each tool's README has more screenshots, and GIFs of [md-bar](bar/README.md) and
[md-launch](launch/README.md) at work.

## What you get

| Tool | What it does | Instead of |
|---|---|---|
| [**md-launch**](launch/README.md) | Apps and their own actions, math, unit conversion, `!bang` searches, clipboard history, files as you type, windows, browser tabs, screenshots and quick AI answers, all from one box | fuzzel, rofi |
| [**md-bar**](bar/README.md) | Workspaces, windows, tray, and panels for CPU, memory, Bluetooth, sound (down to each browser tab), brightness and battery, with a power menu, for niri | waybar |
| [**md-pdf**](pdf/README.md) | Read, highlight, draw on and sign PDFs, then save back to the same file | evince, xournal |
| [**md-image-viewer**](image-viewer/README.md) | Browse folders, crop, and see how a picture looks as a wallpaper | eog, nitrogen |
| [**md-font**](font/README.md) | Preview installed fonts and font files, their weights, metrics and every character | font viewers |
| [**md-record**](record/README.md) | Record the screen, a window or an area, or take a screenshot, with no ffmpeg | screen recorders |
| [**md-dialog**](dialog/README.md) | zenity-compatible dialogs that match the rest of the desktop | zenity |
| [**md-archive**](archive/README.md) | Open archives in Thunar like folders, and edit zip, 7z and tar in place | xarchiver |
| **md-chat** | A chat window for longer AI answers, with code, math and diagrams | |
| [**md-wallpaper**](wallpaper/README.md) | A still or moving wallpaper: Game of Life, a flower garden, a picture or your own shader, with a window to pick and edit it | swaybg |
| [**md-lock**](lock/README.md) | A native lock screen | swaylock |

Take one, a few, or all of them. Each tool installs and uninstalls on its own and leaves the others
working.

## Install

### Dependencies

- Linux on Wayland. md-bar, md-lock, md-wallpaper and the window list in md-launch are made for
  [niri](https://github.com/YaLTeR/niri). md-archive opens archives in Thunar.
- [Zig 0.17.1](https://ziglang.org/download/), at `~/.local/bin/zig` or passed as `ZIG=/path/to/zig`
- [Bun](https://bun.sh/), `make`, `pkg-config` and a C compiler
- Chromium
- For some tools:

| Tool | Needs |
|---|---|
| md-bar | libdbus development files |
| md-archive | `libfuse3` development files |
| md-lock | Linux-PAM, libxkbcommon, Cairo, FreeType |
| md-wallpaper, moving | EGL, GLES and GBM (optional) |
| md-launch clipboard history | `cliphist`, `wl-clipboard` |

[MANIFEST.md](MANIFEST.md) lists everything the tools use, at build time and at run time.

### Build and install

```sh
git clone --recurse-submodules https://github.com/davidnoronha1/minidesktop
cd minidesktop
make install
```

`make install` builds everything and installs it to `~/.local`, with a progress window that shows
each tool as it goes. To pick tools:

```sh
make install TOOLS="launch bar pdf"
```

Then add them to your niri config, for example:

```kdl
spawn-at-startup "md-bar"
spawn-at-startup "md-wallpaper"
binds {
    Mod+Space { spawn "md-launch"; }
    Super+Alt+L { spawn "md-lock" "-f"; }
}
```

`make uninstall` removes everything again, and `make -C pdf uninstall` removes one tool.
`make PRODUCTION=1` makes optimized builds, `make test` runs every tool's tests, and `PREFIX=...`
installs somewhere other than `~/.local`.

## Make it yours

### Change the look

The whole desktop's palette is a handful of CSS variables in [ui/desktop.css](ui/desktop.css):

```css
:root {
  --md-background: #181824;
  --md-panel: #1e1e2e;
  --md-accent: #a4b5ff;
  --md-text: #efeff7;
}
```

Change them and every tool follows. Each app's own styles sit next to its components in
[ui/](ui/README.md), as plain `*.module.css` files.

### Change what it does

The pages are Preact and TypeScript. Run a tool with live reload and edit away:

```sh
cd launch
bun run dev
```

The real native host runs behind Vite, so your edits show up straight away, with real data. For the
bar, `make -C bar reload` rebuilds and restarts just the bar.

Adding a launcher mode is one small file:

```tsx
export const colour = defineMode({
  id: "colour",
  name: "Colours",
  icon: <Palette />,
  claim: (input) => (CSS.supports("color", input) ? { query: input } : null),
  results: (query) => [
    {
      id: "copy",
      title: query,
      icon: <span style={{ background: query, width: 20, height: 20 }} />,
      score: score.answer,
      actions: [{ label: "Copy", run: () => navigator.clipboard.writeText(query) }],
    },
  ],
});
```

Add it to [launch/src/modes/index.ts](launch/src/modes/index.ts) and type a colour into the
launcher. [launch/README.md](launch/README.md) has the rest.

### Build your own tool

Every browser-based tool runs on [aerogel](https://github.com/davidnoronha1/aerogel), a tiny Zig
host that gives a web page a fast bridge to native code and opens it as a desktop window, panel or
dialog. Start with [aerogel's developer guide](aerogel/docs/dev.md), which walks through the whole
API using minidesktop's own tools as examples.

## More

- [VISION.md](VISION.md): why minidesktop is built this way
- [CAPABILITIES.md](CAPABILITIES.md): the shared native pieces (apps, files, niri, tray, AI) and how to reuse them
- [MANIFEST.md](MANIFEST.md): every kernel interface, library, command and path the tools depend on
- Shared code lives in [md-shared/](md-shared/), [ui/](ui/README.md), [viewers/](viewers/) and [tests/](tests/)
- Each tool's folder has a README with all of its options

No license file is included at the top level yet. Vendored parts (pdf.js, geotiff.js, 7-Zip, the
React Bits effects in `ui/bits/`, fonts) keep their own licenses in their folders.
