Follow-up for md-dialog (GTK frontend): dialogs must open as floating popups on tiling compositors without any compositor config.

Measured on niri 26.04 with the earlier build (`niri msg --json windows`): info, question and error (GtkMessageDialog) floated at content size (about 150–180 × 123). entry, password, progress and forms, and file-selection (file and directory) were plain resizable toplevels with no parent, so niri tiled them at 936×1014. niri, sway and others float windows whose min size == max size.

Do:
1. entry, password, progress, forms, question, info, warning, error: `gtk_window_set_resizable(FALSE)`, sized to content (respect --width/--height as fixed sizes when given). Keep the app id `md-dialog`.
2. file-selection: stays resizable, but with a sensible default size (about 760×520, or --width/--height). Document that on niri/sway it needs a float rule, and give the snippet in README.md: `window-rule { match app-id="^md-dialog$"; open-floating true }` (the user's niri config already has it).
3. Web frontend: give its Chromium window a recognizable app id/class if Chromium allows it (e.g. --class / app name), a small content-sized window and no resizing, and document what niri sees.
4. Verify every mode with `md-dialog <mode> --timeout 2` plus `niri msg --json windows` (is_floating and window_size), with the user's float rule temporarily ignored: check by size, not just floating. Report a table: mode, floating, size.
