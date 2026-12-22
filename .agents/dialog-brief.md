You are building `md-dialog`, a minimal zenity replacement for minidesktop. Read /home/david/Projects/minidesktop/VISION.md first. Work ONLY inside /home/david/Projects/minidesktop/dialog/. Don't run sudo, don't install system packages, and don't touch other directories.

## Why
zenity is heavier than needed. minidesktop tools (first md-archive's thunar-archive-plugin script) need a few small dialogs. `md-dialog` must be a **drop-in for this subset of zenity's CLI**, with zenity's semantics: answer on stdout, exit 0 = OK, 1 = cancel/close, 5 = timeout, -1/255 = error. Tools call it as `md-dialog`, falling back to `zenity`, so behaviour must match.

## Subset (exactly these)
- Common: `--title T`, `--width N`, `--height N`, `--timeout S`, `--text T` where relevant (Pango markup off by default; `--no-markup` accepted).
- `--password` (print the password; never echo it, log it or put it anywhere but stdout)
- `--entry --text T [--entry-text DEFAULT] [--hide-text]`
- `--question --text T [--ok-label L] [--cancel-label L]`
- `--info | --warning | --error --text T`
- `--progress --text T [--percentage N] [--pulsate] [--auto-close] [--no-cancel]`: read stdin line by line. A number sets the percent, `# text` sets the label, EOF finishes (auto-close closes at 100 or at EOF if set). Cancel exits 1 immediately. Stay responsive while stdin is idle.
- `--file-selection [--directory] [--save] [--multiple] [--separator S] [--filename PATH] [--confirm-overwrite]`
- `--forms --text T --add-entry LABEL --add-password LABEL --add-combo LABEL --combo-values 'a|b|c'` (repeatable, output fields in order joined with `|` or `--separator`)
Unknown options: print an error naming the option and exit 255, so a caller using something unsupported finds out loudly.

## Implementation: Zig 0.17.1 (~/.local/bin/zig), GTK3 loaded at runtime via dlopen
- GTK3 is installed (Thunar uses it), but the dev headers probably aren't. Don't depend on headers: `dlopen("libgtk-3.so.0")` and declare the few GTK/GLib/GObject functions you need yourself (extern fn pointers resolved with dlsym). Check that the library exists; if GTK can't be loaded, exit 255 with a clear message.
- Use standard GTK widgets (GtkDialog/GtkMessageDialog/GtkFileChooserDialog/GtkProgressBar/GtkEntry/GtkComboBoxText) so it looks like Thunar and follows the GTK theme. On Wayland (the user runs niri) it should just work through GDK's Wayland backend. Set a sensible app id / WM class `md-dialog` so the compositor can float it.
- Progress reading: a GIOChannel/g_unix_fd_add watch on stdin, or a thread posting to the main loop via g_idle_add. Don't block the UI.
- Goals: a tiny binary (report its size, ReleaseSmall) and fast startup (measure time until the window is mapped, or at least until gtk_init returns, versus `zenity --info` if zenity happens to be installed).
- Design the code with a frontend interface (parse args → DialogSpec → frontend.run → Result) so an **aerogel frontend** can be added later: when minidesktop's shared aerogel daemon is running and warm, dialogs could render as small browser windows. Don't build that now; write a short note in README.md on how it would plug in. File selection would still need the native path (or the xdg-desktop-portal FileChooser over D-Bus) because a browser picker doesn't return real paths.

## Build, install, test
- `zig build` (ReleaseSmall option), Makefile: `make`, `make install` (~/.local/bin/md-dialog), `make uninstall`, `make test`.
- Tests: unit tests for argument parsing and output formatting for every mode (including the `--forms` output, separators and unknown-option errors). Integration tests that need a display can run with `--timeout 1` and check exit code 5. Feed `--progress` through a pipe and check it closes correctly with `--auto-close`. If GTK can't open a display in your environment, say so and report what you couldn't test.
- README.md: supported subset, exit codes, differences from zenity, size and startup numbers.

## Report back
Concise report: what's built, binary size, startup time, test results with actual output, anything in the subset that doesn't work yet.
