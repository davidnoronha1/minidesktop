# md-launch

One input for launching applications, math and web searches, for [minidesktop](../VISION.md). It
opens, does what you choose and exits, so it uses no memory while closed. Started again while it is
open, it closes.

![Asking md-launch for an integral and converting 2 lb to kg](docs/ask.gif)

<p align="center">
  <img src="docs/apps.png" alt="md-launch listing applications" width="38%" />
  <img src="docs/files.png" alt="md-launch finding a file and previewing it" width="60%" />
</p>

| Type | Get |
|---|---|
| `fire` | applications by name, kind or keyword; the most used first |
| `2+2`, `5 km to miles`, `=pi` | the result. Enter copies it, Ctrl+Enter continues with it |
| `!gh zig` or `zig !gh` | a search on that site; `!` lists the known ones, any other goes to DuckDuckGo |
| `@c` | clipboard history with text and image previews. Enter copies the selected entry |
| `@f query` | file search |
| `@w query` | open windows (niri). Enter focuses, Ctrl+Enter closes. Also shown above apps by default |
| `@ai query` | an inline AI answer |
| `@t query` | open Chromium tabs. Enter switches to the tab, Ctrl+Enter closes it. Needs the hub and the extension (below) |
| anything else | a DuckDuckGo search |

Start directly in a mode with `md-launch @c`, `md-launch @f`, `md-launch @w`, or `md-launch @ai`.

### Browser tabs (`@t`)

`@t` reads your open tabs from the aerogel daemon's channel hub. Start the daemon with
`aerogel-prod daemon --hub` before md-launch starts it, then load [chromium-tabs/](chromium-tabs/)
in Chromium as an unpacked extension (`chrome://extensions`, Developer mode, **Load unpacked**).
The extension keeps the hub's `tabs` channel up to date on `127.0.0.1:47311`. See
[the hub section of the aerogel guide](../aerogel/docs/dev.md#10-the-channel-hub).

Clipboard history uses `cliphist` and `wl-clipboard`. If your Wayland session does not
already record clipboard history, add these watchers to your compositor startup:

```sh
wl-paste --type text --watch cliphist store
wl-paste --type image --watch cliphist store
```

## Add a mode

Write one file in [src/modes/](src/modes/) and add it to the list in
[modes/index.ts](src/modes/index.ts):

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

[mode.ts](src/mode.ts) describes every field. How modes share the input:

- **Who is asked.** `claim` looks at the text at every key press and returns what to search for, or
  null. With `exclusive: true` no other mode is asked. `prefix: "="` is the short way to say "text
  starting with this is only for me". If nobody claims the text exclusively, every interested mode answers.
- **In what order.** By `score`: `score.answer`, then `score.match(0 to 1)`, then `score.fallback`.
- **When.** An array is drawn at once. A promise joins the list when it resolves, and is dropped if the
  text has changed; pass `signal` to `fetch` to stop the request too. `load` runs once, for data or a
  large library (`import()`).
- **Chaining.** An action that returns `{ input: "!gh " }` puts that in the box instead of closing.

A mode reaches the system through `host`, only for the functions named in its `needs`:

```ts
needs: ["open.url"],
results: (query, { host }) => [... run: () => host("open.url", { url }) ...]
```

TypeScript and the page both check that. It keeps modes honest, but isn't a sandbox, since they share a page.

Register [shared capabilities](../CAPABILITIES.md) and allow their functions in [src/main.zig](src/main.zig).
Expose the types needed by modes in [src/host.ts](src/host.ts).

## How it works

`md-launch` serves its page on a free localhost port and asks the shared
[aerogel daemon](../aerogel/docs/daemon.md) for a window, as [md-dialog](../dialog/README.md) does.
Pages call capabilities through the authenticated Aerogel bridge.

- [src/main.zig](src/main.zig): one instance at a time, and the window
- [src/host.zig](src/host.zig) handles chat handoff and launcher-specific shortcut filtering.
- [apps.zig](../md-shared/src/apps.zig): `.desktop` files, starting programs, and use counts
  (`~/.local/share/aerogel/md-launch/usage.json`)
- [src/router.ts](src/router.ts): sends the text to the modes and merges their answers

Applications with `Terminal=true` run in `$TERMINAL`, or else foot.

## Start time

It starts from nothing each time, so what runs before the first paint matters. What keeps that short:

- The daemon asks the running Chromium for the window directly, without starting a browser process.
- The launcher reads `.desktop` files while the window opens and requests icons in one batch for the rows shown.
- The calculator loads on the first math query. The AI preview reads its provider on first use
  and loads rich text rendering when it sends a request.
- [trimCss.ts](trimCss.ts) leaves out the styles of Radix components the page doesn't use. A component
  you add later gets its styles by itself.

The UI build writes ordinary web assets into `dist/`. After linking, `aerogel-tool package` attaches
that directory to the executable as a plain tar. The launcher supplies its own configuration,
memory-maps the package and serves assets over loopback without gzip. UI changes only require
rebuilding the frontend and repackaging the cached native executable.

## On screen

[md-layer-proxy](../aerogel/wlproxy/README.md) shows it over everything, near the top of the screen, with the
keyboard to itself. [The launcher](src/main.zig) declares its own overlay through
[Aerogel](../aerogel/docs/desktop.md). It can start before the bar.

For niri, instead of fuzzel:

```kdl
Mod+Space hotkey-overlay-title="Launcher" { spawn "md-launch"; }
```

Without the proxy it is an ordinary window, which this floats:

```kdl
window-rule {
    match app-id="^chrome-localhost__md-launch-"
    open-floating true
}
```

## Build, install and test

```sh
make                # zig-out/bin/md-launch, and the aerogel daemon
make run            # opens it from this checkout
make install        # installs md-launch and aerogel-prod to ~/.local/bin
make uninstall
make watch          # compile errors as you save; does not update zig-out
make test           # Zig and TypeScript unit tests, then tests/e2e.py in headless Chromium
```
