test {
    switch (@import("test_options").suite) {
        .bar => {
            _ = @import("tests/dbus.zig");
            _ = @import("tests/icons.zig");
            _ = @import("tests/niri.zig");
            _ = @import("tests/proxy_cfg.zig");
            _ = @import("tests/state.zig");
            _ = @import("tests/tray.zig");
            _ = @import("tests/tray_host.zig");
            _ = @import("tests/tray_icon.zig");
            _ = @import("tests/tray_item.zig");
            _ = @import("tests/tray_menu.zig");
            _ = @import("tests/tray_watcher.zig");
        },
        .sysinfo => unreachable,
        .tray => _ = @import("tests/tray_e2e.zig"),
        .bluetooth => _ = @import("tests/bluetooth_e2e.zig"),
    }
}
