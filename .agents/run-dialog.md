RESUMING. You worked on this earlier in this conversation. Since then a different agent (opencode) continued the work and was paused mid-edit, so files may be half-done and may not build. First re-read the current state of every relevant file and get it building, then finish the spec below. It supersedes earlier instructions where they differ.

---

RESUMING an interrupted task. In /home/david/Projects/minidesktop/dialog/ a previous agent had a working md-dialog (GTK3 frontend, 21/21 integration tests and 13/13 unit tests passing; its original brief is /home/david/Projects/minidesktop/.agents/dialog-brief.md, read it). It was then cut off by a quota limit in the middle of the follow-up below. Files were modified and added (src/core.zig, src/fs_ops.zig, src/ui/dialog.html, edits to frontend.zig, gtk.zig, spec.zig, gtk_frontend.zig), and **the project does not currently build**. First read every file, get it building, and get the original tests passing again, then finish the follow-up. The follow-up spec:

---

Follow-up on md-dialog. Good work so far; now make the UI layer properly swappable and add a second, cross-platform UI layer. Same rules as before: work only in /home/david/Projects/minidesktop/dialog/, no sudo, no system installs. You may READ /home/david/Projects/aerogel (do NOT modify it).

## 1. Refactor: the core owns everything that isn't drawing
Right now `Frontend` is one coarse `run()` and gtk_frontend.zig owns the timeout clock, the stdin reader for `--progress` (g_unix_fd_add, O_NONBLOCK) and part of the result logic. Another UI layer would have to reimplement all of that. Move it into a frontend-independent core:
- **Core** (no GTK, no aerogel imports): arg parsing → DialogSpec (already done), the timeout deadline, reading and parsing progress lines from stdin (its own thread or poll loop; parseProgressLine already exists), cancel semantics, exit codes, output formatting, and zeroing sensitive buffers.
- **Frontend interface**: a small vtable around a *session*, roughly: `open(spec) -> Session`; `Session.post(event)` (thread-safe: progress percent/label update, EOF/auto-close, timeout, close); `Session.wait() -> RawResult` (button pressed + field values, nothing formatted); `Session.close()`. Each frontend only renders the spec, delivers posted events onto its own UI thread/loop (GTK: g_idle_add; web: a bridge message), and reports what the user did. Keep the interface free of GTK and POSIX types so it can compile on other OSes.
- Frontend selection: `--frontend gtk|web|auto` plus env `MD_DIALOG_FRONTEND`. `auto` means: on Linux, gtk if libgtk-3 loads and a display exists, else web. Elsewhere, web. Build options `-Dgtk=` / `-Dweb=` so a build can contain either or both (on non-Linux the gtk frontend is simply not compiled).
- GTK behaviour, binary size and startup must not regress: re-run the existing 21 integration tests and 13 unit tests, plus new unit tests for the core (timeout, progress pump, cancel), using a fake test frontend that implements the interface.

## 2. Add the web frontend (Chromium via aerogel, cross-platform)
- Dialogs rendered as HTML/CSS in a small Chromium app window (aerogel `--app` window, sized from --width/--height or content, title from --title). Respect `prefers-color-scheme`. Keep it a single small static bundle (plain HTML/JS/CSS, no node; there's no npm here).
- Use aerogel as a Zig library dependency (`.path = "../../aerogel"`); read aerogel/CLAUDE.md, docs/library.md, docs/new_microapp.md and demos/bridge_demo. The page gets the spec from native over the bridge. Progress updates are pushed from native with ag_send / onMessage. The result goes back via a native call. Closing the window means cancel (exit 1).
- **File selection must work in the web frontend too**, since that's what makes it cross-platform: write a small web file browser (navigate dirs, show hidden toggle, filter, new folder for --save, multiple select, --confirm-overwrite) backed by native functions `list_dir`, `stat`, `home_dir`, `mkdir`, using real paths. No browser file picker (it doesn't return paths).
- Password field: never log it, and clear it from the page and native memory after use.
- aerogel today starts a cold Chromium per process. A separate agent is adding a shared warm daemon on branch `daemon-mode` in /home/david/Projects/aerogel-daemon. Don't depend on it, but structure the web frontend so switching to "send a launch request to the daemon" later is a small change, and note it in README.md.
- Measure the web frontend's startup (exec until the dialog is visible) and report it next to GTK's. Test every mode with --timeout and progress pipes as for GTK, and test the file browser natives with unit tests.

## Report back
Concise: the new interface (paste the Zig declaration), what moved into the core, test results with actual output for both frontends, binary sizes per build option, startup times for gtk vs web, and anything not working.


---

AFTER the above is done:

Follow-up for md-dialog (GTK frontend): dialogs must open as floating popups on tiling compositors without any compositor config.

Measured on niri 26.04 with the earlier build (`niri msg --json windows`): info, question and error (GtkMessageDialog) floated at content size (about 150–180 × 123). entry, password, progress and forms, and file-selection (file and directory) were plain resizable toplevels with no parent, so niri tiled them at 936×1014. niri, sway and others float windows whose min size == max size.

Do:
1. entry, password, progress, forms, question, info, warning, error: `gtk_window_set_resizable(FALSE)`, sized to content (respect --width/--height as fixed sizes when given). Keep the app id `md-dialog`.
2. file-selection: stays resizable, but with a sensible default size (about 760×520, or --width/--height). Document that on niri/sway it needs a float rule, and give the snippet in README.md: `window-rule { match app-id="^md-dialog$"; open-floating true }` (the user's niri config already has it).
3. Web frontend: give its Chromium window a recognizable app id/class if Chromium allows it (e.g. --class / app name), a small content-sized window and no resizing, and document what niri sees.
4. Verify every mode with `md-dialog <mode> --timeout 2` plus `niri msg --json windows` (is_floating and window_size), with the user's float rule temporarily ignored: check by size, not just floating. Report a table: mode, floating, size.
