# Task: md-pdf becomes a front-end-only installed web app (only pdf/ and the VISION.md row)
No aerogel, no Zig, no native code, no server at run time. Delete what that replaces (src/,
native/, build.zig*, aerogel.cfg.json). Verified on Chromium 159 (working example in
/tmp/claude-1000/s/687546143716/scratchpad/pwa-spike/manual/: cdp.py, run.py, app/):
- PWA.install over --remote-debugging-pipe, then PWA.changeAppUserSettings displayMode
  "standalone" (without it the app opens as a browser tab).
- `chromium --user-data-dir=P --profile-directory=Default --app-id=ID /plain/path.pdf` delivers a
  FileSystemFileHandle to launchQueue, offline, served by the service worker.
- A SYMLINK path fails (NotFoundError): the launcher must `realpath` first. file:// URIs are not
  delivered: pass plain paths. First write prompts once and is remembered; file mode preserved.
Design:
- Launcher `md-pdf` is a small POSIX sh script: resolve paths, exec chromium with the app id.
- One shared profile for installed web apps (${XDG_DATA_HOME:-~/.local/share}/minidesktop/webapps),
  never the user's own Chromium profile, never one per app.
- `make install` serves dist/ on a FIXED localhost port only while installing, installs headless,
  waits until the service worker has cached EVERY asset (incl. pdf.js worker, cmaps, fonts),
  writes our md-pdf.desktop (MimeType=application/pdf, Exec=md-pdf %f) and removes the duplicate
  desktop entry Chromium writes. `make uninstall` reverses it. Re-running updates the cached app.
  navigator.storage.persist(). NEVER run xdg-mime; print the command for the user.
- Keep features: pdf.js annotation editing, large files read by range (File.slice +
  PDFDataRangeTransport), Ctrl+S in place (createWritable), refuse/ask if the file changed on disk
  since opening (size + lastModified), Save As (showSaveFilePicker), open screen
  (showOpenFilePicker, recent files as handles in IndexedDB), unsaved-changes warning, second
  file opens its own window; the same file twice must not silently lose edits.
Testing: HEADLESS only, own HOME/XDG_*/profile; never a window on the user's screen; never touch
the real ~/.local/share. Test install, offline launch, open, annotate, save, conflict, a symlink,
a path with spaces/quotes, 200 MB file. Report what differs from the old md-pdf and what you
could not verify.
