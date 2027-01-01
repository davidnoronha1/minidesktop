# Why opening a window takes this much code

A transparent corner of the bar takes **a pixel rewrite**. A dialog gets a fixed size by **registering its window ID before Chromium creates it**.

This is a map of the workarounds in minidesktop on Linux, with Chromium and niri. It explains what each one buys us and what breaks if we remove it. The [last section](#proposed-window-api) is a proposal. Everything above it describes the current code.

## The shared browser

The bar, launcher, dialog, PDF viewer and image viewer all use the shared Aerogel daemon and
Chromium profile. The bar, launcher and dialog serve their own local pages and ask for custom
windows. The daemon serves both viewers at their own `.localhost` origins and opens ordinary
browser windows for them.

## The bar is a normal browser window pretending to be a panel

Chromium requests an ordinary Wayland window (`xdg_toplevel`). The bar needs a layer surface anchored to the top edge, visible across workspaces, with 34 pixels reserved for it. A floating window rule still leaves the bar on one workspace.

[md-layer-proxy](aerogel/wlproxy/README.md) sits between Chromium and the compositor. It intercepts window creation, matches the Wayland app ID and translates selected windows into `zwlr_layer_surface_v1` panels. Chromium still receives the messages it expects for a normal window.

The awkward part is timing. Chromium requests a window **before** it sends the app ID. Once the compositor assigns the surface a role, the proxy can't just switch it. In dynamic mode the [translator](aerogel/wlproxy/src/translator.zig) only holds requests while a registered widget is waiting for its surface. An unrelated Chromium window can arrive first, so the proxy confirms the exact ID before assigning the layer role. Fixed-size dialogs stay ordinary toplevels and need no hold of their own. An early commit, sync or 100 ms timeout can force the ordinary-window path.

The proxy also has to keep object IDs consistent, translate configure events and acknowledgements, handle popup parents and account for decoration requests. [layer-proxy-design.md](aerogel/docs/layer-proxy-design.md) has the wire diagrams and the Chromium 159 experiments behind these choices.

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

[The page](bar/src/popout.ts) measures the panel and uses the [popout helper](aerogel/ui/src/popout.ts) to send a surface update through the [authenticated bridge](aerogel/src-zig/bridge/bridge.zig). The bridge advertises the configured strip height only to popout-enabled widgets. It supplies the target ID and sends a Unix datagram to `$XDG_RUNTIME_DIR/aerogel/layer.sock`. Chromium delays title changes by about 200 ms in our tests, so sending geometry through the title was too slow.

The current message is `@id HEIGHT KEYBOARD [X Y WIDTH HEIGHT]`. The proxy changes the surface height, keyboard mode and input region while leaving the exclusive zone at 34 px. Tiled windows stay put. Transparency and click-through are independent. The compositor uses the input region to send clicks beside the popout to the window underneath.

The bar requests on-demand keyboard focus on hover so niri can grant it on the first click. Waiting for the click itself is too late. The [control socket](aerogel/wlproxy/src/io.zig) routes each update to the registered widget with that ID. Legacy static configurations still share their updates.

## How the proxy identifies a window

Plain Chromium app windows derive their Wayland ID from the host, path and profile. The port and query are absent. That gives our URLs two jobs.

| Request | How it works today |
|---|---|
| Top bar | [md-bar](bar/src/main.zig) declares a panel anchored to the top, left and right, one pixel taller than the 34 px it reserves, with popouts. Its power menu is an overlay with exclusive keyboard access. |
| Keyboard launcher | [md-launch](launch/src/main.zig) declares an overlay with a 1040 × 600 surface, 120 px top margin and exclusive keyboard access. Without the proxy it opens as an ordinary window. |
| Fixed dialog | [md-dialog](dialog/src/dialog.zig) registers the size alongside a unique ID. The [proxy](aerogel/wlproxy/src/config.zig) sets equal minimum and maximum dimensions. That makes niri and sway float the window. |

**Renaming a route can change desktop behaviour.** Check the matching rules and desktop entries alongside the HTTP routes. Window IDs help with placement. The dialog and launcher use separate random tokens to authorize requests to their local hosts.

### Sharing one browser

The bar, launcher and dialog use [runDesktopWindow](aerogel/docs/desktop.md). The dialog waits for stdin and its timeout on the same loop. All three serve their usual index route. Any one can start the shared browser with the same proxy. The daemon registers each window before launch. The old bar-owned JSON file is unused.

**Upgrading from the static wrapper** requires installing the new proxy, daemon and clients together. Save work before running `aerogel-prod daemon shutdown` once because it closes other daemon windows. Reopen the apps in any order. Subsequent changes to a window rule only need that app to reopen. `make -C bar reload` now restarts only the bar.

### Why a warm browser still needs a launch command

Creating a normal tab via the Chrome DevTools Protocol (CDP) doesn't produce the distinct plain app window the proxy needs. [Aerogel's window manager](aerogel/src-zig/daemon/windows.zig) sends an `--app=URL` request directly through the running profile's [SingletonSocket](aerogel/src-zig/browser/singleton.zig), checking that the peer belongs to the same user. If that fails, it starts a second Chromium process to pass the command to the existing browser. The daemon matches the new page through CDP and tracks it until the window or caller goes away.

When the bar starts the daemon, its [browser flags](bar/src/main.zig) apply to **every app in that daemon**. They reduce background work, disable GPU rendering and try to consolidate renderers by disabling site isolation. That trades isolation and crash containment for memory savings. Keep general web browsing out of this profile. Chromium also takes only the last feature list of each kind, so the bar repeats Aerogel's settings.

## Desktop file opens

[The viewer launcher script](viewers/launch.sh) tells Aerogel which files to grant to the new window.
Aerogel resolves symlinks, checks access, and gives the page tokens scoped to the window. PDFs
open individually and request write access. Images open as a read-only batch. Browser picker and
drop handles operate separately from these launch grants.

## Inside the viewers

- **PDF.js has a second toolbar.** [Radix controls](ui/pdf/Toolbar.tsx) forward actions to the hidden PDF.js controls, preserving editor state, shortcuts and permissions. [CSS](ui/pdf/page.css) keeps the native panels usable below the measured toolbar. A PDF.js upgrade can break these IDs and selectors.
- **Large PDFs and Save.** [The adapter](pdf/src/pdfjs.ts) reads ranges through the launch grant or with `File.slice()`. PDF.js normally waits for a complete download to enable saving, which may never happen here. The adapter enables Save and routes it through [the grant or browser handle](pdf/src/save.ts), checking for external changes before overwrite.
- **Following a link can lose the PDF.** [Linked pages](ui/pdf/App.tsx) open in a sandboxed iframe over the live document. Closing it preserves page position and edits. Sites can refuse embedding, so the dialog has an external-browser action.
- **Dragging out a generated file varies by destination.** [PDF export](pdf/src/export.ts) supplies a file and Chromium's `DownloadURL`, keeping the blob URL alive briefly after the drag. The download button is the fallback.
- **TIFF needs a decoder.** [Image viewer workers](image-viewer/web/tiff.js) decode TIFF separately from the browser's image path. [The viewer](ui/image-viewer/components/TiffImage.tsx) displays a reduced layer and sharpens visible regions as the user zooms.

## Where to look when something breaks

| Symptom | First check |
|---|---|
| Bar refuses to start | Check for a daemon started without the proxy before changing any widget rules. |
| A panel tiles or a dialog ignores its size | Compare the app ID from `niri msg -j windows` with the route and proxy config. A converted layer surface won't appear as an ordinary window. |
| Bar appears but clicks beside a menu go nowhere | Check the input rectangle sent by [popout.ts](bar/src/popout.ts) and the control socket. The colour key only affects pixels. |

## What the tests actually prove

| Check | Coverage and limits |
|---|---|
| [Proxy tests](aerogel/wlproxy/README.md) | `zig build test` in aerogel exercises translation and fixture replay. `make -C aerogel test-live-proxy` uses nested niri to exercise real windows. |
| [Daemon browser harness](tests/headless_daemon.py) | Headless Chromium ignores plain app launches. A stand-in opens tabs and keeps Chromium's test profile away from Aerogel's socket lookup. Window decorations need a desktop test. |
| [PDF tests](pdf/scripts/md_pdf_e2e.py) | Headless tests simulate picker permission answers and use a test server for saving browser-picked files. |
| [Image tests](image-viewer/scripts/e2e_test.py) | Picker shims use temporary browser storage. |
| [Viewer launch tests](viewers/test_launch.py) | Real daemon grants, per-PDF windows, in-place save and conflict detection, and opening and navigating a batch of images. |

After changing Chromium versions, test a real desktop file open, the first picker permission prompt, an in-place save, the window close control and click-through beside a popout. Page screenshots alone miss the buttons Chromium paints outside the page.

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
