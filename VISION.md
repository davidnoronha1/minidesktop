# minidesktop: vision

**One browser, a few good native tools, and small glue that makes them act like one desktop.**

Most bigger desktop apps (PDF viewers, archive managers, media and image viewers) duplicate
work a modern browser already does well enough: rendering, codecs, text, UI. minidesktop
replaces those apps one at a time with tools that run in Chromium, and it integrates with the
native tools that are already good (Thunar, foot, niri) instead of trying to replace them.

## Principles

1. **Realistic DRY, not total DRY.** Don't rebuild what already works well. Thunar is the file
   manager and foot is the terminal. minidesktop plugs into them through standard hooks:
   mime/"Open with" entries, thunar-archive-plugin `.tap` scripts, custom actions,
   thumbnailers and FUSE.
2. **Opt-in, one tool at a time.** There's no platform to install. Each tool is a small,
   independent binary with its own `.desktop` entry. Installing one tool, or two, or all of
   them must work the same way, and removing one must leave nothing broken.
3. **Small launchers, shared heavy lifting.** Each tool's binary only launches: it parses
   arguments and hands off. Browser-based tools share one warm aerogel host (a daemon with a
   warm Chromium), so opening a window costs about 100 ms, not a cold browser start. The
   daemon starts on demand and exits when idle.
4. **Use aerogel only where a UI is needed.** Some tools need no browser at all. Archive
   browsing is a FUSE mount that Thunar opens like any other folder.
5. **Replace only big apps where the browser is good enough.** Tiny utilities stay as they are.
6. **Native speed only where it's felt.** Opening a file should feel instant. Native code
   handles file I/O, decoding the browser can't do, and OS integration. The browser handles UI.

## Layout

```
minidesktop/
  VISION.md
  ui/        shared desktop theme and each minidesktop app's styles, components, and icons
  aerogel/   submodule: the native host, and aerogel/ui (@aerogel/ui), the Preact components and design tokens every page uses
  tests/     shared desktop tests and headless browser helpers
  viewers/   shared launcher and install rules for md-pdf and md-image-viewer
  wallpaper/ md-wallpaper: a cellular automaton as the wallpaper, drawn in Zig (no aerogel daemon, except for the window to choose one)
  lock/      md-lock: native Wayland session lock with a separate PAM worker
  archive/   md-archive: streaming archive library + FUSE mounts + Thunar integration (no aerogel)
  dialog/    md-dialog: tiny zenity-compatible dialogs (aerogel daemon windows)
  launch/    md-launch: applications, math and web searches from one input (aerogel daemon window)
  bar/       md-bar: waybar replacement (niri, Linux only)
  pdf/       md-pdf: PDF viewer/annotator (pdf.js served by the shared Aerogel daemon)
```

Every tool directory builds, installs and uninstalls on its own (`make`, `make install`,
`make uninstall`) and never touches another tool's files; the same commands at the top do all of
them. Only `md-archive` makes itself a default application when installed, because Thunar's archive
plugin uses the default one. For the others that is a documented, explicit step.

See [Editing the UI](ui/README.md) for where to change the desktop theme or restyle one app.

## Tools

| Tool | Replaces | How | Status |
|---|---|---|---|
| `md-archive` | xarchiver | 7-Zip's library (statically linked, all its formats) with async streaming reads; FUSE mount opened in Thunar, writable for zip, 7z and tar; `.tap` for thunar-archive-plugin | in progress |
| `md-dialog` | zenity | zenity-compatible CLI subset; web dialogs in windows of the shared aerogel daemon | in progress |
| `md-launch` | fuzzel | one input whose modes are small TypeScript files; a window of the shared aerogel daemon, on the overlay layer through `md-layer-proxy` | in progress |
| `md-pdf` | evince/atril/xournal | pdf.js annotation editor in the shared Aerogel daemon with scoped file grants and in-place save | in progress |
| `md-image-viewer` | image viewers, azote/waypaper/nitrogen previews | front end only, in aerogel's shared host: a folder picker (read-only), a viewer, and previews of the image as a wallpaper (fill/fit/stretch/center/tile/solid colour); doesn't set the wallpaper | in progress |
| `md-wallpaper` | swaybg | native Zig client that draws every screen's pixels itself; shares its Wayland code with `md-layer-proxy` | in progress |
| `md-bar` | waybar | Chromium app window turned into a layer-shell panel by `aerogel/wlproxy/` (md-layer-proxy); copies the current waybar config and style; event-driven host for niri, audio, backlight and the tray | in progress |

Candidates after that: image viewer, media player (with native remux for codecs the browser
lacks), markdown/document viewer.

## Aerogel's role

The Aerogel daemon shares one Chromium profile across the browser-based tools. It serves app
pages, injects the bridge, and loads native modules as needed. Tool launchers connect to this
shared host to open their windows.

## Non-goals

- Replacing the file manager, terminal, compositor or launcher.
- An all-or-nothing desktop environment.
- Reimplementing formats a mature tool already handles (7-Zip for archives, pdf.js for PDF).
