const std = @import("std");
const item = @import("../src/tray/item.zig");
const splitId = item.splitId;
const tooltipText = item.tooltipText;

test "splitId handles a bus name, a name with a path, and a path" {
    const Case = struct { []const u8, []const u8, []const u8, []const u8 };
    for ([_]Case{
        .{ ":1.1399/org/blueman/sni", "", ":1.1399", "/org/blueman/sni" },
        .{ "/org/custom/Item", ":1.42", ":1.42", "/org/custom/Item" },
        .{ "org.kde.StatusNotifierItem-99-1", "", "org.kde.StatusNotifierItem-99-1", "/StatusNotifierItem" },
    }) |case| {
        const raw, const sender, const service, const path = case;
        const found_service, const found_path = splitId(raw, sender).?;
        try std.testing.expectEqualStrings(service, found_service);
        try std.testing.expectEqualStrings(path, found_path);
    }
    try std.testing.expectEqual(null, splitId("", ":1.42"));
    try std.testing.expectEqual(null, splitId("/no/sender", ""));
}

test "tooltipText combines title and text" {
    for ([_][3][]const u8{
        .{ "Bluetooth Active", "CMF Buds 30%", "Bluetooth Active — CMF Buds 30%" },
        .{ "Network", "Network", "Network" },
        .{ "Network", "   ", "Network" },
        .{ "", "\n", "" },
    }) |case| {
        const text = try tooltipText(std.testing.allocator, case[0], case[1]);
        defer if (std.mem.indexOf(u8, text, "—") != null) std.testing.allocator.free(text);
        try std.testing.expectEqualStrings(case[2], text);
    }
}
