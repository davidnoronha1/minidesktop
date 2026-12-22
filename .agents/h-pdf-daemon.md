# Task: md-pdf runs through the shared daemon, with no native library
Read .agents/followups.md sections 4, 6 and 8, docs/daemon.md, docs/builtin_fs.md, docs/files.md
(aerogel). You may edit aerogel (/home/david/Projects/aerogel, branch file-capability; only if
needed) and minidesktop/pdf plus the aerogel submodule pointer. No other agent is editing these.
- Launch with aerogel.client.launch: explicit read_write file grant and an instance key per
  canonical file; page reads launchArgs.files / onLaunch instead of /_mdpdf/init. Standalone
  fallback (AEROGEL_NO_DAEMON=1) still works.
- Replace pdf/native/ with aerogel's built-in fs (builtinFs + permissions.functions fs_*), then
  delete native/. Check first whether its save path (base-hash append PUT) is covered by the
  file endpoint; keep conflict detection, atomic save and permissions preservation.
- builtinFs roots are static config and take no "~"/$HOME today. If needed add that expansion in
  aerogel (with tests, portable). Narrowest roots that keep open screen and Save As working;
  state how access differs from before, in README and your report.
- Use aerogel.utils; no extern "c" / std.os.linux in md-pdf.
- The build ships the daemon binary where the launcher finds it; make install/uninstall cover it
  (test with a temporary HOME/PREFIX only).
- Commit aerogel first (do not push), then update minidesktop/aerogel from the `local` remote and
  commit the pointer with the pdf changes.
- Verify: pdf e2e over the daemon AND standalone, with a REAL browser exercising fs_* from the
  page (headless where possible; own XDG_RUNTIME_DIR/XDG_DATA_HOME, never the user's daemon),
  including that a path outside the roots is refused; aerogel tests and 4 cross-builds if you
  touched it. Report cold and warm launch times for both modes.
- Update pdf/AEROGEL_NOTES.md for the items this resolves.
