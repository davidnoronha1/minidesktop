Read /home/david/Projects/minidesktop/.agents/bar-common.md first. You are the UI agent: write only
bar/src/ui/bar.html, bar.js, bar.css. The window is exactly screen width x 34px. Match waybar's style.css
and config pixel for pixel (colors, pill backgrounds, spacing 6, hover colors, warning/critical states,
formats, Nerd Font glyphs copied exactly from config.jsonc, fonts "DejaVu Sans","Symbols Nerd Font").
The rgba background alpha can be opaque #1e1e2e if Chromium windows cannot be transparent (they can't here).
Left: launcher, overview, workspaces (show {idx}), taskbar (20px icons; left activate, middle close, right
maximize; fallback letter if icon is null). Center: clock "%a %d %b  %H:%M", tooltip = month calendar,
scrolling it shifts the month. Right: tray (18px icons; left activate, middle secondary, right menu, wheel
scroll; hide Passive), pulseaudio, backlight, battery, power. Hide modules whose state is null.
Tooltips: use the `title` attribute with the same texts as the config. Suppress the context menu, text
selection, image dragging and scrollbars. Clock center must be centred on the screen regardless of side widths.
Verify with a throwaway mock server OUTSIDE the repo (/tmp/md-bar-ui-check/) that serves these files plus
fake state, and a headless Chromium screenshot at 1920x34 (own temporary --user-data-dir); look at it.
