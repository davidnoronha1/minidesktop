const std = @import("std");
const Watcher = @import("../src/tray/watcher.zig").Watcher;

test "items and hosts are listed once and leave with their bus name" {
    var watcher: Watcher = .{ .allocator = std.testing.allocator, .conn = undefined };
    defer watcher.deinit();
    const id, const is_new = try watcher.addItem(":1.5", "/StatusNotifierItem");
    try std.testing.expectEqualStrings(":1.5/StatusNotifierItem", id);
    try std.testing.expect(is_new);
    try std.testing.expect(!(try watcher.addItem(":1.5", "/StatusNotifierItem"))[1]);
    _ = try watcher.addItem(":1.50", "/other");
    watcher.addHost(":1.5");

    watcher.remove(":1.5");
    try std.testing.expectEqual(1, watcher.items.items.len);
    try std.testing.expectEqualStrings(":1.50/other", watcher.items.items[0]);
    try std.testing.expectEqual(0, watcher.hosts.items.len);
}
