const std = @import("std");
const menu = @import("../src/tray/menu.zig");
const Entry = menu.Entry;
const currentId = menu.currentId;
const tidySeparators = menu.tidySeparators;
const cleanLabel = menu.cleanLabel;

test "cleanLabel strips mnemonics and normalizes whitespace" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings("Disconnect Now", try cleanLabel(arena.allocator(), "_Disconnect\tNow"));
    try std.testing.expectEqualStrings("Save _As...", try cleanLabel(arena.allocator(), "Save __As...\n"));
    try std.testing.expectEqualStrings("Quit", try cleanLabel(arena.allocator(), "Quit_"));
}

test "tidySeparators drops leading, repeated and trailing separators" {
    var buf: [6]Entry = undefined;
    var entries: std.ArrayList(Entry) = .initBuffer(&buf);
    for ([_]bool{ true, false, true, true, false, true }, 0..) |separator, i| {
        entries.appendAssumeCapacity(.{ .id = @intCast(i), .separator = separator });
    }
    tidySeparators(&entries);
    try std.testing.expectEqual(3, entries.items.len);
    for ([_]i32{ 1, 2, 4 }, entries.items) |id, e| try std.testing.expectEqual(id, e.id);
}

test "currentId follows an entry to its new id" {
    const entries = [_]Entry{ .{ .id = 7, .path = "\x1fDisconnect" }, .{ .id = 8, .path = "\x1fDisconnect" } };
    try std.testing.expectEqual(8, currentId(&entries, 8, "\x1fDisconnect"));
    try std.testing.expectEqual(7, currentId(&entries, 3, "\x1fDisconnect"));
    try std.testing.expectEqual(null, currentId(&entries, 7, "\x1fConnect"));
}
