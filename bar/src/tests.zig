// Root file aggregating unit tests from all modules.
test {
    _ = @import("state.zig");
    _ = @import("niri.zig");
    _ = @import("audio.zig");
    _ = @import("backlight.zig");
    _ = @import("keyboard.zig");
    _ = @import("icons.zig");
    _ = @import("proxy_cfg.zig");
    _ = @import("bluetooth.zig");
    _ = @import("earbuds.zig");
    _ = @import("live.zig");
    _ = @import("power.zig");
    _ = @import("monitor.zig");
    _ = @import("groups.zig");
    _ = @import("tray.zig");
}
