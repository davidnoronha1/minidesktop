// Root file aggregating unit tests from all modules.
test {
    _ = @import("state.zig");
    _ = @import("niri.zig");
    _ = @import("audio.zig");
    _ = @import("backlight.zig");
    _ = @import("icons.zig");
    _ = @import("proxy_cfg.zig");
}
