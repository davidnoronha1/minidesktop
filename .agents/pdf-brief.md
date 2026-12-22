You are building `md-pdf`, the first aerogel-based tool of minidesktop. Read /home/david/Projects/minidesktop/VISION.md first and follow its principles. Work ONLY inside /home/david/Projects/minidesktop/pdf/. You may READ /home/david/Projects/aerogel but do NOT modify it. If aerogel needs changes, write them up in pdf/AEROGEL_NOTES.md instead. Don't run sudo, don't install system packages, and don't change default mime associations.

## Goal
A PDF viewer with proper annotation editing that runs in Chromium through aerogel and saves annotations straight back to the original file. Viewers are all equally good at opening PDFs. What matters here is (a) good annotation tools and (b) fast native-feeling open and save: `md-pdf file.pdf` opens the window, Ctrl+S writes the file in place, with no Save As/download dialog.

## Decisions already made
- **Use pdf.js, not Chrome's built-in PDF viewer.** The built-in viewer has annotations, but it can only save through a download/Save As dialog and can't be driven from our page. pdf.js has an annotation editor (highlight, free text, ink, stamp/image, signature where available) and `pdfDocument.saveDocument()` returns the bytes, which we write back natively.
- There's no node/bun/npm on this machine. Vendor the official prebuilt pdf.js "generic" dist (download the latest stable release zip from https://github.com/mozilla/pdf.js/releases into pdf/vendor/pdfjs/, and record the version and checksum in pdf/vendor/README). Plain ES modules, no bundler. Keep aerogel's runtime/aerogel.js usage as the docs describe.
- Native side in Zig using aerogel's pure-Zig SDK (runtime/aerogel.zig) and aerogel as a Zig library dependency (`.path = "../../aerogel"`). Read in order: aerogel/CLAUDE.md, docs/library.md, docs/new_microapp.md, docs/c_interface.md, PWA.md, and demos/bridge_demo (the closest template).

## Features
1. `md-pdf [file.pdf]`: launcher. Opens the file in an app window (PWA/standalone window with a minimal custom titlebar if aerogel's PWA mode works; otherwise `--app` mode). Without arguments it shows an open-file screen.
2. Native functions: `open_file(path)` returns the bytes as a blob (use aerogel blob handles for large files, see CLAUDE.md §3) plus metadata (size, mtime); `save_file(path, bytes)` does an atomic write (temp file in the same dir, fsync, rename, preserve permissions); `stat_file` detects external modification before saving and warns on conflict.
3. UI: pdf.js viewer with the annotation editor toolbar enabled. Ctrl+S saves in place, Ctrl+Shift+S saves as a copy (for now a native-side path prompt or a simple in-page path input is fine). Dirty indicator in the title, and a warning when closing with unsaved changes. Window title is the filename.
4. Permissions and sandbox: use aerogel's permission/Landlock config so the app can only read and write the PDF it was given (and its directory for the temp-rename), if aerogel supports that granularity; otherwise document what it can't do.
5. `md-pdf.desktop` with `MimeType=application/pdf;` and `Exec=md-pdf %f`.

## Warm start
A separate agent is adding a shared "daemon mode" to aerogel right now, on branch `daemon-mode` in the worktree /home/david/Projects/aerogel-daemon (one warm Chromium and host serving many apps, with launchers as thin clients). Do NOT depend on that branch. Build md-pdf on /home/david/Projects/aerogel as it is today, but keep the app self-contained (web bundle + native module + manifest/config) and the launcher thin, so it can switch to daemon mode later with minimal change. In AEROGEL_NOTES.md, note anything md-pdf needs from a shared host (passing the file argument to an already-open app, single window per file, per-app file permissions) and measure the current cold-start time (launcher exec until the PDF is rendered) as a baseline.

## Build, install, test
- `zig build` / Makefile targets: `make`, `make run FILE=...`, `make install` (user-level: ~/.local/bin and ~/.local/share/applications, plus the app's assets wherever the binary expects them, or package it as a single aerogel binary if the packager works), `make uninstall`.
- Test for real with /usr/bin/chromium: open a sample PDF (generate one or download a small public-domain one into pdf/testdata), add a highlight + free text + ink annotation programmatically or via the pdf.js API, save, then verify the saved file contains the annotations (e.g. re-open with pdf.js in a headless check, or grep for /Annot entries; poppler-glib is installed if useful). Report actual output.
- README.md in pdf/: what it does, dependencies, install, how to make it the default PDF handler (the explicit xdg-mime command for the user to run), and known limitations.

## Report back
At the end, print a concise report: what's built, what was tested and passed (actual output), cold-start time, what's untested or broken, and the aerogel gaps you found.
