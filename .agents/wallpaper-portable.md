md-wallpaper (in /home/david/Projects/minidesktop/wallpaper) currently assumes niri and swaybg. The user wants it to work on any Wayland compositor and on X11, not tied to niri.

Read first:
- /home/david/Projects/minidesktop/VISION.md
- wallpaper/README.md and all of wallpaper/src, native/src, web/ and scripts/
- the aerogel submodule docs it builds against: minidesktop/aerogel/docs/files.md and CLAUDE.md

Ground rules:
- minidesktop is a monorepo, and wallpaper/ is a plain folder in it.
- Don't commit, push, or touch git config. Leave changes uncommitted; the lead verifies and commits them.
- No sudo. Don't install system packages.
- Never run, restart, or kill a wallpaper setter (swaybg, feh, xwallpaper, hyprpaper, etc.) or change the user's real wallpaper or compositor config. The tool only previews and prints commands. Tests must use fixtures and headless Chromium.
- Keep the app small, and keep the native side sandboxed as it is now.

## Goals
1. **Session detection.** Work out Wayland vs X11 (WAYLAND_DISPLAY, DISPLAY, XDG_SESSION_TYPE) and which compositor or desktop is running (XDG_CURRENT_DESKTOP, NIRI_SOCKET, SWAYSOCK, HYPRLAND_INSTANCE_SIGNATURE, etc.). Show it in the UI, and let the user override it.
2. **Output discovery that doesn't depend on a compositor CLI.**
   - Wayland: talk the Wayland protocol directly in pure Zig. Connect to $WAYLAND_DISPLAY, bind wl_output (v4 gives name and description) and zxdg_output_manager_v1 (logical size), and compute the buffer size for fractional scale the way swaybg does. No libwayland dependency if a small hand-written client is reasonable; justify it if not.
   - X11: RandR. Prefer a tiny pure-Zig X11 client over $DISPLAY (MIT-MAGIC-COOKIE from XAUTHORITY) using RandR GetMonitors. Otherwise dlopen libxcb/libXrandr if present, falling back to parsing `xrandr --listmonitors`.
   - Keep the existing `niri msg` / `swaymsg` / `wlr-randr` paths only as fallbacks, and keep manual entry.
   - Add unit tests with recorded protocol bytes or fixtures.
3. **Wallpaper backends.** Map the preview modes to each backend's real behavior, and preview exactly what that backend would do. If a backend's math differs from swaybg's, implement its math and cite the source file and function. Detect which backends are installed (PATH lookup only, never run them) and let the user pick one. Grey out modes a backend can't do.
   - swaybg: any wlroots or layer-shell compositor: sway, niri, Hyprland, river, labwc, wayfire, KDE Plasma (it supports layer-shell).
   - hyprpaper and swww: optional, if cheap to add.
   - X11: feh (`--bg-fill/--bg-max/--bg-scale/--bg-center/--bg-tile`, `--image-bg`) and xwallpaper (`--zoom/--maximize/--stretch/--center/--tile`, `--output`).
   - GNOME (Wayland or X11): no layer-shell, so swaybg won't work there. Offer the `gsettings set org.gnome.desktop.background picture-uri[-dark] ... picture-options zoom|scaled|stretched|centered|wallpaper` command, with its mode mapping.
   - KDE: optionally the plasma-apply-wallpaperimage command.
4. **Persistent-config snippet per environment**, in place of the hard-coded niri line:
   - niri `spawn-at-startup`
   - sway/i3 `exec_always` or `output * bg`. Sway's own `output bg` is worth offering, since it takes the same modes as swaybg.
   - Hyprland `exec-once`
   - river init
   - labwc autostart
   - X11 ~/.xprofile / ~/.xinitrc (or ~/.fehbg note)
   - GNOME: gsettings already persists, so no snippet.

   Quote correctly for each format and test the escaping with tricky paths (the existing testdata has `it's $HOME \`café\`.png`).
5. **UI.** One "Command" row (apply now) plus one "Autostart / config" row whose label names the detected environment, with a dropdown to switch. The apply-now note must fit the backend (e.g. "pkill swaybg first" only for swaybg). Update README.md.

## Verify (report actual output)
- `zig build`, `zig build test --summary all` and `make e2e` all pass. Extend the e2e test to cover at least swaybg, feh, xwallpaper and gsettings command output, and the niri, sway and Hyprland snippets.
- Live on this machine (niri on Wayland, eDP-1 1920×1080 scale 1): the pure-Zig Wayland output discovery returns the same result as `niri msg --json outputs`. If an X server is reachable (e.g. Xwayland's DISPLAY), also run the X11 RandR path against it and report.
- Screenshots in wallpaper/docs (regenerate the existing ones, and add one showing the backend and environment picker). Look at them yourself and fix any layout problems.

## Report back
Concise: design and why, the backend/mode mapping table with sources, files changed, test output, and anything left undone.
