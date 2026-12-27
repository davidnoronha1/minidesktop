# minidesktop

**One browser, a few good native tools, and small glue that makes them act like one desktop.**

minidesktop is a set of small, independent desktop tools for a Linux Wayland session (built
around [niri](https://github.com/YaLTeR/niri), Thunar and foot). Each tool replaces one bigger
app: a PDF viewer, an archive manager, a launcher, a bar, a lock screen. Tools that need a UI run
as windows of one shared, warm Chromium through [aerogel](https://github.com/davidnoronha1/aerogel),
so a window opens in about 100 ms instead of a cold browser start. Tools that don't need a UI
(archives, the wallpaper, the lock screen) are plain native programs.

You can install one tool, a few, or all of them. Removing one leaves the others working.

See [VISION.md](VISION.md) for the reasoning behind the design.

---

## Tools

| Tool | Replaces | What it is | Docs |
|---|---|---|---|
| `md-launch` | fuzzel | One input for apps, math, unit conversion, `!bang` web searches, clipboard history (`@c`), files (`@f`), niri windows (`@w`), browser tabs (`@t`) and inline AI answers (`@ai`) | [launch/](launch/README.md) |
| `md-chat` | — | Markdown chat window for AI answers (code, KaTeX math, Mermaid, SVG). `@ai` in md-launch hands off to it | [chat/](chat/) |
| `md-bar` | waybar | Top panel for niri: workspaces, windows, system info, tray and a power menu. A Chromium window turned into a layer-shell panel by `md-layer-proxy` | [bar/](bar/README.md) |
| `md-dialog` | zenity | zenity-compatible dialogs (`--progress`, `--file-selection`, …) as aerogel daemon windows | [dialog/](dialog/README.md) |
| `md-pdf` | evince / atril / xournal | pdf.js viewer and annotator with in-place save | [pdf/](pdf/README.md) |
| `md-image-viewer` | image viewers, wallpaper previewers | Image viewer that also previews a picture as a wallpaper (fill, fit, stretch, center, tile). Never changes your wallpaper | [image-viewer/](image-viewer/README.md) |
| `md-font` | font viewers | Preview installed fonts and font files (`.ttf`, `.otf`, `.woff`, `.woff2`) | [font/](font/) |
| `md-record` | screen recorders | Record the screen, a window or a selection (by default H.264 in `.mkv`) with Chromium's own encoders, no ffmpeg | [record/](record/README.md) |
| `md-archive` | xarchiver | FUSE mount for archives, opened in Thunar like a folder. Writable for zip, 7z and tar. Uses 7-Zip's library, no browser | [archive/](archive/README.md) |
| `md-wallpaper` | swaybg | Game of Life, a flower garden, or your own GLSL shader as the wallpaper. Native Zig, no browser | [wallpaper/](wallpaper/README.md) |
| `md-lock` | swaylock | Native Wayland session lock with a separate PAM worker. No browser | [lock/](lock/README.md) |

All tools are in progress.

---

## How it fits together

```mermaid
flowchart LR
    subgraph Launchers ["Tool binaries (small, exit fast)"]
        L[md-launch]
        P[md-pdf]
        D[md-dialog]
        B[md-bar]
    end

    subgraph Daemon ["aerogel daemon (starts on demand, exits when idle)"]
        H[HTTP server + bridge]
        C[Shared Chromium profile]
        Hub["Channel hub (--hub, optional)"]
    end

    subgraph Native ["Native-only tools"]
        A[md-archive → FUSE → Thunar]
        W[md-wallpaper]
        K[md-lock]
    end

    L & P & D & B -->|"launch over daemon.sock"| H
    H --> C
    B -.->|"layer-shell"| LP[md-layer-proxy]
    L -.->|"@t tabs"| Hub
    Ext[md-launch Tabs extension] -.-> Hub
```

- **Launchers only launch.** Each tool's binary parses its arguments and asks the shared aerogel
  daemon for a window. The daemon starts itself the first time and exits after 5 idle minutes.
- **Native code only where it's felt.** File I/O, decoding the browser can't do, and OS
  integration (niri, PipeWire, D-Bus, PAM, FUSE) are in Zig. The UI is Preact + Radix Themes.
- **Shared code is a source dependency.** [md-shared](md-shared/) holds the capabilities several
  tools use (desktop entries and icons, file roots, the AI provider, dialogs, niri, sysinfo, tray).
  Each tool compiles what it imports. See [CAPABILITIES.md](CAPABILITIES.md).
- **Shared look.** [ui/](ui/README.md) holds the desktop theme and shared components on top of
  `@aerogel/ui`.

---

## Requirements

- Linux with a Wayland compositor. `md-bar`, `md-lock`, `md-wallpaper` and the `@w` mode expect
  **niri**; `md-archive` expects **Thunar**.
- **Zig 0.17.1**. The Makefiles look for it at `~/.local/bin/zig`; set `ZIG=/path/to/zig` otherwise.
- **[Bun](https://bun.sh/)** for the front ends.
- A **Chromium-family browser** for the aerogel daemon.
- Per tool, only if you build it:
  - `md-archive`: `libfuse3` development files and `pkg-config`
  - `md-lock`: a C compiler, Linux-PAM, libxkbcommon, Cairo, FreeType with WOFF2
  - `md-bar`: libdbus development headers (tray and sysinfo)
  - `md-launch` clipboard mode: `cliphist` and `wl-clipboard`

---

## Getting started

```sh
git clone --recurse-submodules https://github.com/davidnoronha1/minidesktop
cd minidesktop
```

The `aerogel` submodule URL is relative (`../aerogel.git`), so it follows however you cloned
minidesktop: HTTPS or SSH. In an older clone, run `git submodule sync` once to pick that up.

### Build, test, install

From the top, these run for every tool:

```sh
make build              # build all tools (Debug)
make build PRODUCTION=1 # ReleaseSafe
make test               # md-shared tests, then each tool's tests
make install            # installs to ~/.local, with an md-dialog progress window
make uninstall
```

One tool at a time:

```sh
make build-pdf
make install TOOLS="launch bar"   # or ./install.sh launch bar
make -C pdf run
```

Every tool folder has the same targets for itself: `build`, `test`, `install`, `uninstall`,
`clean`, and most have `run`. `PREFIX=…` changes the install location, and `V=1` shows the raw
commands.

Only `md-archive` makes itself a default application on install, because Thunar's archive plugin
uses the default one. To make md-pdf or md-image-viewer the default, set it yourself, for example
`xdg-mime default md-pdf.desktop application/pdf`.

---

## Optional setup

### AI answers (`@ai` and md-chat)

Both use NVIDIA NIM chat completions. Set `NVIDIA_API_KEY`, or write
`~/.config/md-chat/provider.json`:

```json
{
  "model": "nvidia/nemotron-3.5-lightning-30b-a3b",
  "endpoint": "https://integrate.api.nvidia.com/v1/chat/completions",
  "api_key": "…",
  "enable_thinking": false
}
```

All fields are optional. The values above are the defaults (except `api_key`).

### Browser tabs in md-launch (`@t`)

`@t` lists and switches between your open Chromium tabs. It needs two things:

1. The aerogel daemon's channel hub, on `127.0.0.1:47311`. Set `AEROGEL_HUB=1` in your session
   (for example in niri's `environment {}` block), and whichever tool starts the daemon turns the
   hub on. Or start the daemon yourself with `aerogel-prod daemon --hub`. See
   [aerogel's hub docs](aerogel/docs/hub.md).
2. The **md-launch Tabs** extension loaded in the Chromium you browse with: open
   `chrome://extensions`, turn on Developer mode, **Load unpacked**, and pick
   [launch/chromium-tabs/](launch/chromium-tabs/).

Without the hub, `@t` shows "Start aerogel daemon with --hub to enable browser tabs". An aerogel
that has the hub on its own port (davidnoronha1/aerogel#2) is needed for `AEROGEL_HUB` and for
apps to keep their saved data when the hub is on.

---

## Repository layout

```text
minidesktop/
├── aerogel/        submodule: the native host, md-layer-proxy, and @aerogel/ui
├── md-shared/      capabilities shared by several tools (Zig + TypeScript)
├── ui/             desktop theme and shared components
├── viewers/        shared launcher and install rules for md-pdf and md-image-viewer
├── tests/          shared desktop tests and headless browser helpers
├── launch/ chat/ bar/ dialog/ pdf/ image-viewer/ font/ record/
│                   tools that run as aerogel daemon windows
├── archive/ wallpaper/ lock/
│                   native-only tools
├── design/         mockups and wallpaper explorations
├── VISION.md       why the project is shaped this way
├── CAPABILITIES.md how to add a shared capability to a tool
└── WORKAROUNDS.md  known browser and compositor workarounds
```

## Further reading

- [VISION.md](VISION.md): principles and non-goals
- [CAPABILITIES.md](CAPABILITIES.md): md-shared modules and how to use them
- [WORKAROUNDS.md](WORKAROUNDS.md): workarounds and why they exist
- [aerogel's docs](aerogel/README.md#documentation): the daemon, bridge, file grants, desktop windows
