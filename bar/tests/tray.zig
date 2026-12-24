const std = @import("std");
const Tray = @import("../src/tray/tray.zig").Tray;
const TestApp = @import("test_app.zig").TestApp;

extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;

test "without a session bus the tray stays empty" {
    _ = setenv("DBUS_SESSION_BUS_ADDRESS", "unix:path=/nonexistent", 1);
    var app: TestApp = undefined;
    try app.init();
    defer app.deinit();
    var tray: Tray = .{ .icons = undefined };
    try tray.start(app.host("tray"));
    defer tray.stop();
    try tray.run(.{ .activate = .{ .id = ":1.1" } });
    try tray.run(.menu_close);
    try std.testing.io.sleep(.fromMilliseconds(50), .awake);
    try std.testing.expectEqual(null, tray.at);
    try app.expectChannels("{}");
}
