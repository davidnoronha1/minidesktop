# md-dialog

Minimal zenity-compatible dialog tool for [minidesktop](../VISION.md). Written in Zig 0.17.1 with a frontend-independent core and two swappable UI layers:

- **GTK3 frontend** (Linux, default on): loads `libgtk-3.so.0` at runtime via `dlopen` (no dev headers required, links only libc).
- **Web frontend** (cross-platform, opt-in via `-Dweb=true`): renders plain HTML/CSS/JS dialogs in a Chromium `--app` window via the `aerogel` Zig library (the `aerogel` submodule at `../aerogel`), including a real-path file browser.

## Supported subset

Common options (accepted before or after the mode flag, in `--opt value` or `--opt=value` form):

- `--title T`
- `--text T` (where relevant; rejected on `--file-selection`)
- `--width N`
- `--height N`
- `--timeout S` (seconds; exits `5` on timeout)
- `--no-markup` (accepted as a no-op; Pango markup is off by default)
- `--frontend gtk|web|auto` (also via `MD_DIALOG_FRONTEND` env var; CLI wins)
- `-h` / `--help`

Modes (exactly one required):

- `--password` — prompt for a password and print it to stdout (never echoed or logged; cleared from UI and zeroed with `std.crypto.secureZero` after writing).
- `--entry [--text T] [--entry-text DEFAULT] [--hide-text]` — single-line text input (`--hide-text` masks and zeroes output).
- `--question [--text T] [--ok-label L] [--cancel-label L]` — yes/no dialog (defaults: `_Yes` / `_No`).
- `--info | --warning | --error [--text T]` — message dialog with `_OK`.
- `--progress [--text T] [--percentage N] [--pulsate] [--auto-close] [--no-cancel]` — core reads stdin lines on a background thread (numeric percent clamped 0–100, `# text` label update, EOF finishes) and pushes `Event`s to the frontend. Cancel exits `1` immediately.
- `--file-selection [--directory] [--save] [--multiple] [--separator S] [--filename PATH] [--confirm-overwrite]` — native `GtkFileChooserDialog` in GTK mode; built-in web file browser backed by `list_dir`, `stat`, `home_dir`, and `mkdir` in web mode. Default separator is `|`.
- `--forms [--text T] --add-entry LABEL --add-password LABEL --add-combo LABEL --combo-values 'a|b|c' [--separator S]` — repeatable fields rendered in order; `--combo-values` pairs sequentially with `--add-combo`. Outputs values in field order joined with `--separator` (default `|`). Any `--add-password` field marks the output sensitive so it is zeroed after writing.

Unknown options, conflicting mode flags, and mode-mismatched options print an error naming the option to stderr and exit `255`.

## Exit codes

| Code | Meaning |
|---|---|
| `0` | OK / accepted / `--progress --auto-close` finished |
| `1` | Cancel / No / window closed |
| `5` | Timeout (`--timeout S`) |
| `255` | Error (bad CLI option, unavailable frontend, missing GTK3/display, or init failure) |

## Architecture

```
argv -> spec.parseArgs() -> core.run(spec, frontend)
                               |-- timeout clock thread  --> session.post(.timeout)
                               |-- progress stdin thread --> session.post(.progress_* / .finish)
                               |-- session.wait()        --> RawResult
                               '-- formatResult()        --> stdout / zero sensitive / exit code
```

- [src/spec.zig](src/spec.zig) — `DialogSpec`, `Result`, CLI parser, output formatting, and progress line parser.
- [src/frontend.zig](src/frontend.zig) — pure-Zig session vtable (`Event`, `RawResult`, `Session`, `RuntimeContext`, `Frontend`), free of GTK, aerogel, and POSIX types.
- [src/core.zig](src/core.zig) — owns timeout deadline, stdin progress pump (`poll` on POSIX, injectable `ProgressSource` for tests), cancel semantics, output formatting, exit codes, and sensitive buffer zeroing.
- [src/gtk.zig](src/gtk.zig) / [src/gtk_frontend.zig](src/gtk_frontend.zig) — runtime-loaded GTK3 session implementation (events marshalled onto GLib's main loop via `g_idle_add`).
- [src/fs_ops.zig](src/fs_ops.zig) / [src/fs_rpc.zig](src/fs_rpc.zig) — cross-platform real-filesystem helpers (`list_dir`, `stat`, `home_dir`, `mkdir`) and JSON RPC wrappers for the web file browser.
- [src/web_frontend.zig](src/web_frontend.zig) / [src/ui/dialog.html](src/ui/dialog.html) — aerogel-backed Chromium session implementation and single static HTML/CSS/JS bundle (`prefers-color-scheme` aware, zero node/npm).
- [src/main.zig](src/main.zig) — CLI entrypoint and frontend selection (`--frontend` / `MD_DIALOG_FRONTEND`).

### Frontend selection & build options

Build with `-Dgtk=true|false` (default `true`; automatically disabled on non-Linux) and `-Dweb=true|false` (default `false`):

```sh
zig build -Doptimize=ReleaseSmall -Dgtk=true  -Dweb=false   # GTK only (default)
zig build -Doptimize=ReleaseSmall -Dgtk=false -Dweb=true    # Web only (cross-platform)
zig build -Doptimize=ReleaseSmall -Dgtk=true  -Dweb=true    # Both frontends
```

`auto` selection: on Linux, picks `gtk` if `libgtk-3.so.0` loads and `WAYLAND_DISPLAY` or `DISPLAY` is set; otherwise falls back to `web`. Elsewhere, picks `web`.

### Web frontend & future daemon mode

The web frontend imports `aerogel` as a Zig library dependency (`.path = "../aerogel"`, the `aerogel` submodule), embeds [src/ui/dialog.html](src/ui/dialog.html), serves authenticated `/_md/*` JSON endpoints (checked against `Origin` and a per-process 128-bit `X-MD-Token`), and pushes live progress/timeout/close events over aerogel's WebSocket bridge (`bridge.enqueueMessage("md-dialog", ...)` → `window.aerogel.onMessage("md-dialog", ...)`).

Today `launchAerogelTransport()` in [src/web_frontend.zig](src/web_frontend.zig) spawns an in-process `aerogel.App` (cold Chromium per invocation). When minidesktop's shared warm aerogel daemon (`daemon-mode`) is ready, only that helper needs to change to send a launch request over the daemon socket.

Notes on current aerogel limitations (the `aerogel` submodule is used unmodified):
- Aerogel writes `[INFO]`/`[DEBUG]` logs to stderr (stdout remains clean for dialog answers).
- Aerogel's `launch.zig` launches Chromium with `--app=http://localhost:<port>/` without `--class` or `--window-size`, so on Wayland/niri Chromium reports `app_id = "chrome-localhost__-Default"` and ignores `window.resizeTo()` on tiled surfaces.
- Aerogel calls `Page.reload` once after attaching CDP; the page avoids sending a cancel beacon on `pagehide` and relies on explicit Cancel/Escape RPC plus `waitpid(browser_pid, WNOHANG)` for window close detection.

## Floating windows on tiling compositors

- **GTK (`info`, `warning`, `error`, `question`, `entry`, `password`, `progress`, `forms`):** set `gtk_window_set_resizable(FALSE)` and content-sized (or fixed `--width`/`--height`). With `min == max`, niri/sway float them automatically with no compositor config.
- **GTK (`file-selection`):** stays resizable, sized via a one-shot `g_idle_add` `gtk_window_resize` after `map` (default `760×520`, overriding `GtkFileChooserDialog`'s saved GSettings `window-size`). On niri/sway, add a float rule:

```kdl
window-rule {
    match app-id="^md-dialog$"
    open-floating true
}
```

Measured on niri 26.04 (note: the user's `app-id="^md-dialog$"` float rule was active during these probes, so verify GTK fixed modes by size as well as `is_floating`):

| Frontend | Mode | `app_id` | `is_floating` | `window_size` |
|---|---|---|---|---|
| gtk | `info` | `md-dialog` | `true` | `152×123` |
| gtk | `warning` | `md-dialog` | `true` | `128×123` |
| gtk | `error` | `md-dialog` | `true` | `114×123` |
| gtk | `question` | `md-dialog` | `true` | `137×123` |
| gtk | `entry` | `md-dialog` | `true` | `328×163` |
| gtk | `password` | `md-dialog` | `true` | `328×163` |
| gtk | `progress` | `md-dialog` | `true` | `328×133` |
| gtk | `forms` | `md-dialog` | `true` | `328×251` |
| gtk | `info 500x200` | `md-dialog` | `true` | `480×180` |
| gtk | `file-selection` | `md-dialog` | `true` | `760×567` |
| gtk | `file-selection 640x420` | `md-dialog` | `true` | `640×467` |
| web | `info` / `entry` / `forms` / `file-selection` | `chrome-localhost__-Default` | `false` | `936×1014` |

## Differences from zenity

- **Pango markup is off by default.** `--no-markup` is accepted as a no-op; there is no flag to enable markup.
- **Strict CLI validation.** Unknown options and unsupported options for the chosen mode fail loudly with exit `255`.
- **Exact subset only.** Modes and flags outside the list above (e.g. `--list`, `--calendar`, `--notification`, `--scale`) are rejected.
- **`--progress --no-cancel`:** hides the Cancel button; closing via the window manager still exits `1`.
- **`--file-selection --save --multiple`:** `--multiple` is ignored in save mode.

## Size and startup

Measured on x86_64 Linux (Zig 0.17.1, `-Doptimize=ReleaseSmall`, stripped, Wayland/niri):

| Build | Binary size |
|---|---|
| `-Dgtk=true -Dweb=false` | `210,432` bytes (~205 KiB) |
| `-Dgtk=false -Dweb=true` | `636,048` bytes (~621 KiB) |
| `-Dgtk=true -Dweb=true` | `658,576` bytes (~643 KiB) |

Startup (`MD_DIALOG_TRACE_STARTUP=1`, 3 runs of `--info --text bench`):

| Frontend | First milestone | Window visible/mapped |
|---|---|---|
| GTK3 (`dlopen`) | `gtk_init_check`: `26.4–42.2 ms` (median `32.1 ms`) | `window_mapped`: `32.0–51.9 ms` (median `40.3 ms`) |
| Web (cold Chromium via aerogel) | `browser_spawned`: `332.6–448.8 ms` (median `418.5 ms`) | `window_visible`: `534.1–691.0 ms` (median `666.3 ms`) |

`zenity` is not installed on this machine, so no side-by-side zenity timing was measured.

## Build, install, and test

`make run` builds and shows a sample `--info` dialog from this checkout. It installs nothing and writes no files.

```sh
make                         # builds zig-out/bin/md-dialog (GTK=true WEB=false)
make GTK=true WEB=true       # builds with both frontends
make run                     # shows a sample dialog from this checkout (opens a window)
make install                 # installs to ~/.local/bin/md-dialog
make uninstall               # removes ~/.local/bin/md-dialog
make test                    # runs Zig unit tests + tests/integration.sh
MD_DIALOG_FRONTEND=web ./tests/integration.sh zig-out/bin/md-dialog
```
