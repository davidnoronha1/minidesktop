Read /home/david/Projects/minidesktop/.agents/bar-common.md first. You are the TRAY agent: write only
bar/src/tray.zig implementing the API there (module-level `create` etc. may be declared inside `Tray` too,
but `pub fn create` must be reachable as `tray.create` and `tray.Tray`).

Implement StatusNotifierItem support over the session D-Bus:
- No dbus -dev packages are installed. Load libdbus-1.so.3 at runtime (std.DynLib or dlopen; libc is linked)
  and declare the needed prototypes and structs yourself. If it is missing, the tray stays empty.
- Be a StatusNotifierHost. waybar may currently own org.kde.StatusNotifierWatcher: in that case use it
  (read RegisteredStatusNotifierItems, follow its signals), and request the watcher name with queueing so md-bar
  takes over when waybar exits. When we own it, implement the watcher (RegisterStatusNotifierItem/Host,
  properties, signals, NameOwnerChanged cleanup; items may register a bus name or an object path).
- Item properties: Title, ToolTip, Status, IconName, IconThemePath, IconPixmap, AttentionIconName, ItemIsMenu,
  Menu. Follow NewIcon/NewStatus/NewTitle/NewToolTip. Icons go out as data: URLs: themed icon files
  (IconThemePath, ~/.local/share/icons, /usr/share/icons hicolor/Papirus/Adwaita, /usr/share/pixmaps; png/svg)
  or IconPixmap (ARGB32 big-endian; pick ~36px; encode as BMP with alpha or PNG with stored deflate blocks).
- activate -> Activate(x,y); secondary -> SecondaryActivate; scroll -> Scroll; menu (or activate on a
  menuOnly item) -> read com.canonical.dbusmenu (AboutToShow, GetLayout), show the entries in
  `fuzzel --dmenu` (indent submenus, mark toggles, skip hidden/disabled/separators), then send Event "clicked".
  Run that off the D-Bus loop so the tray stays responsive.
Put unit tests (`test` blocks) in the file for the pure parts, and write a tiny throwaway main OUTSIDE the repo
(/tmp/md-bar-tray-check/) to verify against the real session bus read-only: list items (currently blueman and
nm-applet). Do not activate or click the user's real items. Verify with `zig test` / `zig build-exe -lc`.
