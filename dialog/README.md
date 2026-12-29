# md-dialog

Minimal zenity-compatible dialog tool for [minidesktop](../VISION.md). The dialogs are HTML pages
in a window of the shared [aerogel daemon](../aerogel/docs/daemon.md); the program is Zig 0.17.1.

## Supported subset

Common options (accepted before or after the mode flag, in `--opt value` or `--opt=value` form):

- `--title T`
- `--text T` (where relevant; rejected on `--file-selection`)
- `--width N`
- `--height N`
- `--timeout S` (seconds; exits `5` on timeout)
- `--no-markup` (accepted as a no-op; text is never markup)
- `--frontend gtk|web|auto` (accepted and ignored: there is one frontend)
- `-h` / `--help`

Modes (exactly one required):

- `--password` — prompt for a password and print it to stdout (never echoed or logged; cleared from UI and zeroed with `std.crypto.secureZero` after writing).
- `--entry [--text T] [--entry-text DEFAULT] [--hide-text]` — single-line text input (`--hide-text` masks and zeroes output).
- `--question [--text T] [--ok-label L] [--cancel-label L]` — yes/no dialog (defaults: `_Yes` / `_No`).
- `--info | --warning | --error [--text T]` — message dialog with `_OK`.
- `--progress [--text T] [--percentage N] [--pulsate] [--auto-close] [--no-cancel]` — reads stdin lines (numeric percent clamped 0–100, `# text` updates the label; at EOF the bar fills and OK is enabled, or with `--auto-close` the dialog closes). Cancel exits `1` immediately. Beyond zenity, [steps](#progress-with-steps) can be listed.
- `--file-selection [--directory] [--save] [--multiple] [--separator S] [--filename PATH] [--confirm-overwrite]` — a file browser in the page, backed by aerogel's [`builtinFs`](../aerogel/docs/builtin_fs.md) functions. Default separator is `|`.
- `--area-selection --filename PICTURE [--text T]` — not in zenity: fills the screen with the picture, usually a screenshot, to drag over a part. Prints `x,y WIDTHxHEIGHT`, for the whole screen if nothing is selected.
- `--forms [--text T] --add-entry LABEL --add-password LABEL --add-combo LABEL --combo-values 'a|b|c' [--separator S]` — repeatable fields rendered in order; `--combo-values` pairs sequentially with `--add-combo`. Outputs values in field order joined with `--separator` (default `|`). Any `--add-password` field marks the output sensitive so it is zeroed after writing.

Unknown options, conflicting mode flags, and mode-mismatched options print an error naming the option to stderr and exit `255`.

## Progress with steps

A line of `--progress` input that is a JSON object adds a step to a list under the bar, or replaces
the step with the same `step`. A line can be 4095 bytes long. [install.sh](../install.sh) uses it.

```json
{"step":"bar","label":"md-bar","state":"running","detail":"Compiling md-bar","seconds":12}
```

`state` is `waiting`, `running`, `done`, `warning` or `failed`. `detail` and `seconds` are optional,
as is `log`, text shown below the step. Give the window room with `--width` and `--height`.

A line that starts with `| ` is terminal output. All of it is behind a **Show output** toggle, and
new lines appear as they arrive: `make 2>&1 | sed -u 's/^/| /' | md-dialog --progress`.

## Exit codes

| Code | Meaning |
|---|---|
| `0` | OK / accepted / `--progress --auto-close` finished |
| `1` | Cancel / No / window closed |
| `5` | Timeout (`--timeout S`) |
| `255` | Error (bad CLI option, no aerogel daemon, or the daemon could not open a window) |

## How it works

`md-dialog` serves its page from an in-process aerogel app on a free localhost port and asks the
daemon for a window on it (`aerogel.client.openWindow`, the daemon's `window` command), starting
the daemon if none is running. Chromium is already warm after the first dialog, and no browser is
started per dialog.

- [src/main.zig](src/main.zig): command line and exit codes.
- [src/spec.zig](src/spec.zig): `DialogSpec`, the CLI parser, output joining and progress lines.
- [src/dialog.zig](src/dialog.zig): the server, progress input, timeout, and writing the answer.
- [ui/dialog/](../ui/dialog/): the page and its styles.

The [shared dialog capability](../md-shared/src/dialog.zig) exposes `dialog.spec`, `dialog.submit`
and `dialog.cancel` on Aerogel's authenticated bridge. The page URL carries a random token
to protect the bridge secret. Only the file chooser gets filesystem commands.
When `md-dialog` exits, the daemon closes its window. Closing the window exits with code 1.

The daemon binary is found as for any aerogel launcher: `AEROGEL_DAEMON`, then `aerogel-prod`
next to `md-dialog`, then `PATH`.

## Window size and floating

`--width` and `--height` override the default size. [Aerogel](../aerogel/docs/desktop.md)
registers that size with [md-layer-proxy](../aerogel/wlproxy/README.md) before Chromium opens the
window, even when the dialog starts the daemon. niri and sway float fixed-size windows.

Without the proxy, tiling compositors may ignore
the size and tile the dialog. On niri, a window rule floats it:

```kdl
window-rule {
    match app-id="^chrome-localhost__md-dialog-"
    open-floating true
}
```

## Differences from zenity

- **No markup.** `--no-markup` is accepted as a no-op.
- **Strict CLI validation.** Unknown options and options of another mode fail with exit `255`.
- **Exact subset only.** Modes and flags outside the list above (e.g. `--list`, `--calendar`, `--notification`, `--scale`) are rejected.
- **`--progress --no-cancel`:** hides the Cancel button; closing the window still exits `1`.
- **`--file-selection --save --multiple`:** `--multiple` is ignored in save mode.
- **`--timeout`** counts from the start of the program, not from when the window appears.
- **stderr** also carries aerogel's log lines; stdout has only the answer.
- **The daemon is shared.** `md-bar` needs it started with its browser wrapper, so if `md-dialog`
  starts the daemon first, `md-bar` refuses to start until `aerogel daemon shutdown`.

## Size and startup

x86_64 Linux, `-Doptimize=ReleaseSmall`: the binary is about 740 KiB. In headless Chromium, from
starting the program to the dialog being drawn: about 120 ms with the daemon running, and about
350 ms when the daemon and Chromium have to be started too. These are not measurements of a window
on screen.

## Build, install and test

```sh
make                # zig-out/bin/md-dialog, and the aerogel daemon
make run            # shows a sample dialog from this checkout (opens a window)
make install        # installs md-dialog and aerogel-prod to ~/.local/bin
make uninstall      # removes ~/.local/bin/md-dialog
make watch          # compile errors as you save; does not update zig-out
make test           # unit tests, CLI tests and tests/e2e.py
```

[tests/e2e.py](tests/e2e.py) drives every mode through a daemon of its own in headless Chromium,
so it needs no display and leaves a running daemon alone. `MD_DIALOG_SHOTS=DIR` saves screenshots.
