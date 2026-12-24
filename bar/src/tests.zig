// Root file aggregating unit tests from all modules.
test {
    _ = @import("state.zig");
    _ = @import("niri.zig");
    _ = @import("icons.zig");
    _ = @import("proxy_cfg.zig");
    _ = @import("live.zig");
    _ = @import("tray/tray.zig");
    _ = @import("tray/host.zig");
    _ = @import("tray/watcher.zig");
    _ = @import("tray/item.zig");
    _ = @import("tray/menu.zig");
    _ = @import("tray/icon.zig");
    _ = @import("tray/dbus.zig");
}
