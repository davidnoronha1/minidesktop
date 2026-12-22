# md-pdf

Fast, native-feeling PDF viewer and annotator for **minidesktop**, built on Mozilla **pdf.js** (vendored, no Node/npm/bundler) and **aerogel** (pure-Zig native SDK).

- `md-pdf file.pdf` opens the PDF directly in a Chromium app window.
- Annotate with pdf.js's built-in editor toolbar (**highlight**, **free text**, **ink**, **stamp/image**, **signature**, comments, undo/redo).
- **`Ctrl+S`** writes annotations **straight back to the original file** atomically (temp file in same directory, `fsync`, `rename`, preserving POSIX permissions) with no download or Save As dialog.
- **`Ctrl+Shift+S`** saves as a copy.
- Detects **external modifications** (`stat_file` mtime/size check before saving) and prompts before overwriting.
- Tracks unsaved changes with a `• ` dirty indicator in the window title and warns on close (`beforeunload`).

## Dependencies

- Linux (x86_64/arm64) with Landlock LSM recommended (tested on ABI v7)
- Zig `0.17.x` (uses the `aerogel` submodule at `../aerogel` as a Zig path dependency)
- `/usr/bin/chromium` (or another Chromium-family browser supported by aerogel)
- Python 3 (only at build time to assemble `dist/` from vendored `vendor/pdfjs/`)
- No Node.js, npm, or bun required.

Vendored `pdf.js` version and SHA-256 are recorded in [vendor/README](vendor/README).

## Build & Test

```sh
make            # builds ReleaseFast md-pdf + libnative.so and assembles dist/
make testdata   # generates testdata/sample.pdf (already included)
make test       # runs Zig native unit tests (atomic save, permissions, conflict detection)
make run FILE=testdata/sample.pdf
```

End-to-end test with real `/usr/bin/chromium` (adds Highlight + FreeText + Ink annotations, saves in place, verifies permissions & `/Annots`, verifies Landlock blocks `/etc/hosts`, verifies external-modification conflict detection, tests Save As copy, and re-opens the saved PDF to verify annotations round-trip):

```sh
python3 scripts/e2e_test.py
```

## Install / Uninstall

User-level install (does **not** touch system packages or default MIME associations):

```sh
make install
```

Installs:
- `~/.local/bin/md-pdf` — thin launcher executable
- `~/.local/share/md-pdf/` — self-contained app bundle (`index.html`, pdf.js assets, `aerogel.cfg.json`, `native/libnative.so`)
- `~/.local/share/applications/md-pdf.desktop` — `MimeType=application/pdf;`, `Exec=md-pdf %f`
- `~/.local/share/icons/hicolor/scalable/apps/md-pdf.svg`

To remove everything `make install` placed:

```sh
make uninstall
```

### Make `md-pdf` the default PDF viewer (explicit opt-in)

`md-pdf` never changes default MIME associations on its own. To make it your default handler for PDF files, run:

```sh
xdg-mime default md-pdf.desktop application/pdf
```

To verify:

```sh
xdg-mime query default application/pdf
```

## CLI & Shortcuts

| Usage / Key | Action |
|---|---|
| `md-pdf file.pdf` | Open `file.pdf` (sandboxed to `file.pdf`'s parent directory) |
| `md-pdf` | Open-file screen (path input, recent files, file picker, drag & drop) |
| `md-pdf --no-sandbox [file.pdf]` | Disable Landlock filesystem sandboxing (debugging) |
| `md-pdf --no-browser [file.pdf]` | Start host server only (used by automated tests) |
| `Ctrl+S` | Save annotations in place (atomic write) |
| `Ctrl+Shift+S` | Save as a copy |
| `Ctrl+O` | Show open-file screen |

## Architecture

- **Native module** ([native/src/main.zig](native/src/main.zig)) — pure-Zig aerogel SDK: `open_file` (mints a file-capability token via `ag_file_grant` and revokes the previous one — zero bytes read), `revoke_file`, `stat_file`, and `save_file` (used only for **Save As Copy** when creating a new path that has no grant yet; auto-grants the new file afterwards).
- **Launcher** ([src/main.zig](src/main.zig)) — thin Zig executable embedding `aerogel` as a library, granting the CLI PDF via `app.files.?.grantWithInfo(...)`, configuring per-file Landlock permissions, and serving `/_mdpdf/init` + `/_mdpdf/rendered`.
- **Frontend** ([web/md-pdf.js](web/md-pdf.js), [web/md-pdf.css](web/md-pdf.css)) — plain ES module integration around untouched Mozilla `pdf.js` (`vendor/pdfjs/`):
  - Opens granted files by HTTP byte range (`rangeChunkSize: 262144`, `disableAutoFetch: true`, `disableStream: true`).
  - Opens picker / drag-and-drop `File` objects via `PDFDataRangeTransport` backed by `file.slice().arrayBuffer()`.
  - Saves in place with incremental append-style `PUT /_aerogel/file/<token>` (`X-Aerogel-Base-Length` + `X-Aerogel-Base-Sha256` via `crypto.subtle`), falling back to a full streaming `PUT` on `409`.
  - Handles dirty title (`• filename.pdf`), `beforeunload`, conflict modal (`412`), Save As modal, open-file screen, and Window Controls Overlay CSS.
- **Self-contained bundle** (`dist/` + `aerogel.cfg.json`) — structured so switching to aerogel's upcoming shared daemon mode requires minimal change.

## Known Limitations

- **Window Controls Overlay / PWA mode is disabled** (`pwa: false`, uses `--app=<url>`) because aerogel's current `findInstalledAppId()` ignores origin/port; `manifest.json` and WCO CSS are already wired up for when aerogel supports origin-stable PWAs or daemon mode.
- **Directory-level Landlock granularity**: when launched with a file argument, Landlock grants read/write access to the PDF's *parent directory* (required both for atomic temp-file + rename and because aerogel's `sandbox.zig` passes directory-only access flags). When launched with **no** arguments, `$HOME` and `/tmp` are allowed so the open-file screen can open/save paths chosen later.
- **File picker (`Choose file…` / drag & drop)** does not expose the real filesystem path in Chromium, so files opened that way must be saved via `Ctrl+Shift+S` (Save As copy). Opening by CLI, desktop entry, path input, or Recent list enables in-place `Ctrl+S`.
- **Cold-start latency**: ~728 ms end-to-end on the current one-host-per-app aerogel runtime (details and daemon-mode notes in [AEROGEL_NOTES.md](AEROGEL_NOTES.md)).
- **Large PDF benchmark** (`python3 scripts/bench_large.py`, headless Chromium):
  - **320.0 MiB image-heavy PDF (32 pages)**: range loading reduced bytes fetched until first render from **320.0 MiB → 10.7 MiB** (6 Range requests), renderer + GPU RSS from **1067.5 MiB → 742.7 MiB** (−325 MiB), and time to first render from **854.6 ms → 627.0 ms** (jump to page 32: **184.9 ms**).
  - **7.0 MiB 2,000-page text PDF**: non-grouped page objects caused pdf.js to fetch all 28 chunks (`7.3 MiB`); standard PDFs with page dicts grouped up front fetch only the needed ranges.
- **No single-instance deduplication yet**: opening the same PDF twice opens two windows (depends on daemon-mode window registry).
- **`beforeunload` in Chromium `--app` windows**: shows Chromium's standard "Leave site?" prompt when closing with unsaved edits.
