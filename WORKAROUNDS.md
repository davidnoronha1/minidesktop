# Why opening a window takes this much code

A PDF can take **two windows** to open. A transparent corner of the bar takes **a pixel rewrite**. A dialog gets a fixed size by **registering its window ID before Chromium creates it**.

This is a map of the workarounds in minidesktop on Linux, with Chromium and niri. It explains what each one buys us and what breaks if we remove it. The [last section](#proposed-window-api) is a proposal. Everything above it describes the current code.

## Two ways to get a window

```text
md-bar, md-dialog, md-launch              md-pdf, md-wallpaper
   │ each hosts its own local page           │ installed shell launcher
   ▼                                         ▼
Aerogel daemon                            Chromium --app=URL
   │ opens a window in a warm browser        │ same profile as installed PWA
   ▼                                         │ service worker serves cached page
Chromium  ──►  md-layer-proxy                │
                     │ if started by bar     │
                     ▼                       ▼
                    niri                    niri
```

The daemon uses its own browser profile. The viewers share a separate `aerogel/webapps` profile and need no running daemon or HTTP server after installation. A fix in wlproxy will have no effect on the PDF window.

## The bar is a normal browser window pretending to be a panel

Chromium requests an ordinary Wayland window (`xdg_toplevel`). The bar needs a layer surface anchored to the top edge, visible across workspaces, with 34 pixels reserved for it. A floating window rule still leaves the bar on one workspace.

[md-layer-proxy](aerogel/wlproxy/README.md) sits between Chromium and the compositor. It intercepts window creation, matches the Wayland app ID and translates selected windows into `zwlr_layer_surface_v1` panels. Chromium still receives the messages it expects for a normal window.

The awkward part is timing. Chromium requests a window **before** it sends the app ID. Once the compositor assigns the surface a role, the proxy can't just switch it. In dynamic mode the [translator](aerogel/wlproxy/src/translator.zig) only holds requests while a registered widget is waiting for its surface. An unrelated Chromium window can arrive first, so the proxy confirms the exact ID before assigning the layer role. Fixed-size dialogs stay ordinary toplevels and need no hold of their own. An early commit, sync or 100 ms timeout can force the ordinary-window path.

The proxy also has to keep object IDs consistent, translate configure events and acknowledgements, handle popup parents and account for decoration requests. [WL_PROXY_DESIGN.md](WL_PROXY_DESIGN.md) has the wire diagrams and the Chromium 159 experiments behind these choices.

### Transparency is a green screen

```text
[CSS paints #010302] → [Chromium renders opaque ARGB pixels]
                                       │ shared wl_shm buffer
                                       ▼
                       [proxy replaces exact matches with RGBA 0,0,0,0]
                                       │ same buffer
                                       ▼
                       [niri composites the desktop behind the holes]
```

The [keyer](aerogel/wlproxy/src/keyer.zig) maps the shared pixel storage writable and edits it in place before the compositor reads it. This avoids a second full-frame copy. Chromium reuses pixels between buffers, so scanning just the reported damage would miss some matches. The proxy scans the whole committed widget buffer and clears the opaque region.

Three consequences matter when styling a widget.

- Any exact match disappears, even inside an icon. Blended edge pixels can leave a fringe.
- The proxy clears startup frames until it sees a key, hiding the initial white flash. A mismatch between the [shared CSS](aerogel/ui/src/widget.css) and the [registration](aerogel/src-zig/desktop.zig) can leave a widget blank.
- This path needs accessible ARGB8888 shared-memory buffers. GPU-backed buffers would need different handling. CSS opacity alone cannot reveal the desktop through Chromium's opaque page.

### A popout is a taller bar

```text
┌───────────────────────────────────────────┐
│                34 px bar                  │  reserved work area
├───────────────────────────┬───────────────┤
│                           │    popout     │
│   transparent, clicks     │    receives   │  extra surface height
│   reach apps beneath      │    clicks     │
└───────────────────────────┴───────────────┘
```

[The page](bar/src/ui/popout.ts) measures the panel and uses the [popout helper](aerogel/ui/src/popout.ts) to send a surface update through the [authenticated bridge](aerogel/src-zig/bridge/bridge.zig). The bridge advertises the configured strip height only to popout-enabled widgets. It supplies the target ID and sends a Unix datagram to `$XDG_RUNTIME_DIR/aerogel/layer.sock`. Chromium delays title changes by about 200 ms in our tests, so sending geometry through the title was too slow.

The current message is `@id HEIGHT KEYBOARD [X Y WIDTH HEIGHT]`. The proxy changes the surface height, keyboard mode and input region while leaving the exclusive zone at 34 px. Tiled windows stay put. Transparency and click-through are independent. The compositor uses the input region to send clicks beside the popout to the window underneath.

The bar requests on-demand keyboard focus on hover so niri can grant it on the first click. Waiting for the click itself is too late. The [control socket](aerogel/wlproxy/src/io.zig) routes each update to the registered widget with that ID. Legacy static configurations still share their updates.

## How the proxy identifies a window

Plain Chromium app windows derive their Wayland ID from the host, path and profile. The port and query are absent. That gives our URLs two jobs.

| Request | How it works today |
|---|---|
| Top bar | `/md-bar-<nonce>` becomes `chrome-localhost__md-bar-<nonce>-Default`, matched by the [bar's rule](bar/src/proxy_cfg.zig). |
| Keyboard launcher | [md-launch](launch/src/main.zig) declares an overlay with a 640 × 440 surface, 160 px top margin and exclusive keyboard access. Without the proxy it opens as an ordinary window. |
| Fixed dialog | [md-dialog](dialog/src/dialog.zig) registers the size alongside a unique ID. The [proxy](aerogel/wlproxy/src/config.zig) sets equal minimum and maximum dimensions. That makes niri and sway float the window. |
| Distinct viewer windows | `/md-pdf` and `/md-wallpaper` give the compositor distinct IDs even though both hosts are `localhost`. Their ports keep browser storage separate. |

**Renaming a route can change desktop behaviour.** Check the matching rules and desktop entries alongside the HTTP routes. Window IDs help with placement. The dialog and launcher use separate random tokens to authorize requests to their local hosts.

### Sharing one browser

The bar, launcher and dialog use [runDesktopWindow](aerogel/docs/desktop.md). The dialog waits for stdin and its timeout on the same loop. All three serve their usual index route. Any one can start the shared browser with the same proxy. The daemon registers each window before launch. The old bar-owned JSON file is unused.

**Upgrading from the static wrapper** requires installing the new proxy, daemon and clients together. Save work before running `aerogel-prod daemon shutdown` once because it closes other daemon windows. Reopen the apps in any order. Subsequent changes to a window rule only need that app to reopen. `make -C bar reload` now restarts only the bar.

### Why a warm browser still needs a launch command

Creating a normal tab via the Chrome DevTools Protocol (CDP) doesn't produce the distinct plain app window the proxy needs. [Aerogel's window manager](aerogel/src-zig/daemon/windows.zig) sends an `--app=URL` request directly through the running profile's [SingletonSocket](aerogel/src-zig/browser/singleton.zig), checking that the peer belongs to the same user. If that fails, it starts a second Chromium process to pass the command to the existing browser. The daemon matches the new page through CDP and tracks it until the window or caller goes away.

When the bar starts the daemon, its [browser flags](bar/src/proxy_cfg.zig) apply to **every app in that daemon**. They reduce background work, disable GPU rendering and try to consolidate renderers by disabling site isolation. That trades isolation and crash containment for memory savings. Keep general web browsing out of this profile. Chromium also takes only the last feature list of each kind, so the bar repeats Aerogel's settings. The [viewer launcher](pwa/launcher.in) supplies placeholder Google API keys to suppress a warning strip on unbranded Chromium builds.

## Why a PDF can open two windows

The installed PWA gets desktop file handles through `launchQueue`. Chromium also draws its own window buttons there. Window Controls Overlay lets us draw around those buttons, but Chromium owns the icons and hit targets. With niri's `prefer-no-csd`, a plain `--app=URL` window gives us the whole surface. Passing file paths to this invocation didn't deliver them to the viewer in our tests.

The [launcher](pwa/launcher.in) uses both modes for desktop file opens. An empty launch needs only the plain window.

```text
                 md-pdf file.pdf
                ┌───────┴───────┐
                ▼               ▼
     plain viewer ?receive    installed PWA --app-id
                │               │ Chromium delivers file handles
                │◄── offer ─────┤
                ├── inbox ID ──►│
                │◄── handles ───┤
     check read │               │
     permission ├── received ──►│ closes
                ▼
         open in viewer
```

The [handoff](pwa/launch.ts) uses same-origin BroadcastChannels, a random inbox per waiting viewer and a Web Lock to serialize offers. The first responding viewer gets the batch. PDFs launch individually. Images stay together for navigation. A pointer press, keypress, drop or 45-second timeout ends the wait. It removes `?receive` from its address so reloading won't volunteer it again.

If the target lacks read permission, it declines and closes. If the handler gets no acknowledgement within three seconds, it opens the file itself. **Acknowledgement means the handle was readable.** Rendering may still fail, and saving can still require Chromium's write permission. The launcher resolves symlinks first because the installed file handler can't deliver them directly.

To isolate a handoff issue, try the installed window directly.

```sh
MD_PDF_PWA=1 md-pdf file.pdf
MD_WALLPAPER_PWA=1 md-wallpaper image.png
```

### Why installation involves a browser

[The shared Makefile](pwa/webapp.mk) runs Aerogel's headless PWA installer on fixed localhost ports, 5189 for PDF and 5190 for wallpaper. The [service worker](pwa/sw.js) precaches the build under a content-derived cache name. It maps viewer navigation back to the cached root page. The viewer and its receiver share the same origin and profile, preserving IndexedDB handles and settings. Changing the port gives the app a different storage origin.

Chromium can regenerate its own desktop shortcuts. The installer redirects Chromium's integration into a private data directory, publishes the project's launcher and calls [cleanup_desktop.py](pwa/cleanup_desktop.py) to retire known duplicate shortcuts and carry over applicable MIME associations. A stale Chromium shortcut can bypass the plain-window launcher entirely.

## Inside the viewers

- **PDF.js has a second toolbar.** [Radix controls](pdf/src/Toolbar.tsx) forward actions to the hidden PDF.js controls, preserving editor state, shortcuts and permissions. [CSS](pdf/src/page.css) keeps the native panels usable below the measured toolbar. A PDF.js upgrade can break these IDs and selectors.
- **Large PDFs and Save.** [The adapter](pdf/src/pdfjs.ts) reads ranges with `File.slice()`. PDF.js normally waits for a complete download to enable saving, which may never happen here. The adapter enables Save and routes it through [the file handle](pdf/src/save.ts), checking for external changes before overwrite.
- **Following a link can lose the PDF.** [Linked pages](pdf/src/App.tsx) open in a sandboxed iframe over the live document. Closing it preserves page position and edits. Sites can refuse embedding, so the dialog has an external-browser action.
- **Dragging out a generated file varies by destination.** [PDF export](pdf/src/export.ts) supplies a file and Chromium's `DownloadURL`, keeping the blob URL alive briefly after the drag. The download button is the fallback.
- **TIFF needs a decoder.** [Wallpaper workers](wallpaper/web/tiff.js) decode TIFF separately from the browser's image path. [The viewer](wallpaper/src/components/TiffImage.tsx) displays a reduced layer and sharpens visible regions as the user zooms.

## Where to look when something breaks

| Symptom | First check |
|---|---|
| Bar refuses to start | Check for a daemon started without the proxy before changing any widget rules. |
| A panel tiles or a dialog ignores its size | Compare the app ID from `niri msg -j windows` with the route and proxy config. A converted layer surface won't appear as an ordinary window. |
| Bar appears but clicks beside a menu go nowhere | Check the input rectangle sent by [popout.ts](bar/src/ui/popout.ts) and the control socket. The colour key only affects pixels. |
| File opens in a window with Chromium buttons | Check which desktop entry ran and whether the viewer acknowledged the handoff. Try the direct PWA commands above to isolate the file handler. |
| Viewer opens an old build offline | Check that `make install` updated the same profile and port as the installed launcher. Rebuilding `dist/` alone leaves the installed cache unchanged. |

## What the tests actually prove

| Check | Coverage and limits |
|---|---|
| [Proxy tests](aerogel/wlproxy/README.md) | `zig build test` in aerogel exercises translation and fixture replay. `make -C aerogel test-live-proxy` uses nested niri to exercise real windows. |
| [Daemon browser harness](pwa/headless_daemon.py) | Headless Chromium ignores plain app launches. A stand-in opens tabs and uses a different profile so Aerogel takes the fallback path. This can't verify window decorations. |
| [PDF tests](pdf/scripts/md_pdf_e2e.py) | Headless tests simulate permission answers and use a test server for disk writes. The two-window test supplies a real browser-storage handle through a simulated launch queue and verifies ink saves after the receiver closes. |
| [Image tests](wallpaper/scripts/e2e_test.py) | Picker and launch shims use temporary browser storage. They exercise multi-image handoff and navigation. |

After changing Chromium versions, test a real desktop file open, the first permission prompt, an in-place save, the two corner controls and click-through beside a popout. Page screenshots alone miss the buttons Chromium paints outside the page.

## Runtime window registration

See the [developer guide](aerogel/docs/desktop.md) and the [wire protocol](aerogel/wlproxy/README.md).

```text
app declares widget, size, transparency and popout policy
                       │
                       ▼
                 Aerogel daemon ─── register ID + rule ──► wlproxy
                       │       ◄─── acknowledgement ──────┘
                       ▼
                open --app=URL
                       │
               update by window ID
                       │
              unregister on close
```

[Aerogel](aerogel/src-zig/daemon/windows.zig) waits for acknowledgement before opening the page. It releases the registration when the window closes or launch fails. In dynamic mode the proxy tracks shared-memory pools from the first Wayland connection, even when the first window is opaque. A later transparent widget may reuse a pool that Chromium already created.

After building the tools, run `python3 tests/live_desktop.py` in a Wayland session. It uses nested niri to check dialog-first startup, targeted focus changes, reopening the bar and opening the launcher while the dialog stays alive.
