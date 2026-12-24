const std = @import("std");
const Tray = @import("../src/tray/tray.zig").Tray;
const aerogel = @import("aerogel");

extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;

test "without a session bus the tray stays empty" {
    const alloc = std.testing.allocator;
    _ = setenv("DBUS_SESSION_BUS_ADDRESS", "unix:path=/nonexistent", 1);
    const never = struct {
        fn change(_: ?*anyopaque, _: []const u8) void {
            @panic("the tray has something");
        }
    }.change;
    var loop: aerogel.Tasks = try .init(alloc, std.testing.io);
    defer loop.deinit();
    const tray: *Tray = try .create(alloc, &loop, undefined, .{ .ctx = null, .on_change = never });
    defer tray.destroy();
    try loop.start();
    tray.send(.{ .kind = .activate, .id = ":1.1" });
    try std.Io.sleep(std.testing.io, .fromMilliseconds(50), .awake);
    try std.testing.expectEqual(null, tray.at);
}
