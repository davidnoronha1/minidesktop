# md-pdf

PDF viewer and annotator for **minidesktop**: Mozilla **pdf.js** (vendored, no Node, no bundler) in an
installed Chromium web app. Front end only: no server and no native code when it runs.

- `md-pdf file.pdf` opens the file in its own app window. Double-clicking a PDF does the same once
  md-pdf is the default viewer.
- pdf.js's annotation editor: highlight, free text, ink, stamp, signature, comments, undo and redo.
- **Ctrl+S** writes the annotations back to the same file (File System Access API `createWritable`,
  which writes a swap file and renames it over the original, so a failed write leaves the old file).
- **Ctrl+Shift+S** saves a copy. **Ctrl+O** opens another file. "← Close file" in the title bar
  returns to the open screen; the ✕ there closes the window.
- A file changed by another program or window since it was opened is detected before a save; you
  choose between Save As, reloading from disk, or overwriting.
- The window title shows `• ` while there are unsaved changes, and closing with changes asks first.
- Recent files are kept as file handles in IndexedDB, so the open screen lists them without paths.
- "Open folder…" lists a folder's PDFs. Where Chromium refuses a folder (such as ~/Downloads),
  "Browse folder (read-only)" lists the top-level PDFs of a folder chosen with a plain file input.
  Those files open read-only: Save asks for a new file.

Files are read with `File.slice()`, so large PDFs load by range.

## How it is built

| Part | Where |
|---|---|
| Web app (pdf.js viewer plus md-pdf glue) | `src/main.tsx`, `src/md-pdf.module.css`, `web/manifest.json`, `web/icon.svg` |
| Shared title bar, buttons, modal and toast (Preact) | `@aerogel/ui`, in [`../aerogel/ui`](../aerogel/ui) |
| Service worker template (precaches every asset, offline) | `../pwa/sw.js` |
| Assembled app | `dist/` (from `scripts/build_dist.sh`: POSIX sh and awk, no compiler) |
| Launcher script template | `../pwa/launcher.in` (sh; becomes `$PREFIX/bin/md-pdf`) |
| Run, install and uninstall targets (shared with md-wallpaper) | `../pwa/webapp.mk` |
| Desktop entry | `md-pdf.desktop` |

Vendored pdf.js version and SHA-256: [vendor/README](vendor/README).

## Install

`make install` needs [aerogel](../aerogel) (its `install-pwa` command) and headless Chromium, once:

```sh
make install                 # builds dist/, installs the web app, launcher and desktop entry
make uninstall
```

What the install does:

1. `aerogel install-pwa` serves `dist/` on `localhost:5189` only while installing. The port is fixed
   because a web app's identity is its origin.
2. It waits until the service worker is active (its install step has cached every asset), installs
   the app headlessly into the shared profile `$XDG_DATA_HOME/aerogel/webapps`, and sets it to
   standalone display.
3. It removes the duplicate desktop entry Chromium writes, then writes `md-pdf` (the launcher) and
   `md-pdf.desktop` (with `MimeType=application/pdf`) under `PREFIX`.

Re-running `make install` updates the cached app. Variables: `PREFIX`, `WEBAPPS`, `CHROMIUM`,
`AEROGEL`, `PORT`.

The default PDF viewer is never changed by make. To set it yourself:

```sh
xdg-mime default md-pdf.desktop application/pdf
```

After install the app runs without any server: the launcher starts Chromium with the shared profile
and `--app-id`, and the service worker serves the app from its cache. Paths given to the launcher are
resolved with `realpath` first, because Chromium cannot deliver a symlink path to the file handler.

## Build and run

```sh
make build              # dist/ only
make run                # opens the working copy in a window (served from dist/, nothing installed)
make run FILE=x.pdf     # installs the working copy, then opens x.pdf in it (see the warning below)
make test               # end-to-end tests in headless Chromium, in temporary HOME and XDG folders
```

`make run` uses `aerogel app` (see `aerogel/docs/web_app.md`). `FILE=` installs the working copy into
the shared web app profile and replaces the installed md-pdf, so `make run FILE=...` prints a
warning. Run `make install` from the version you want to restore it.

`make test` builds the aerogel submodule on demand (`AEROGEL=...` uses another build) and takes a free
port of its own, never 5189. It includes a 200 MB PDF (`MD_PDF_BIG_MB=...` changes the size).

## Not verified

Chromium's file handling did not open a window when run headless here, so the path from
`md-pdf file.pdf` (launch queue to a file handle) was not verified on a real display. The
`make test` suite covers the install, the launcher's argument handling, drops (including a drop right
after start), Save in place, conflicts, denied permission, symlinks, paths with spaces, folders, the
read-only browse, a 200 MB file and offline start. Not verified on a real display: the browser's own
file picker and the folder picker that Chromium refuses.
