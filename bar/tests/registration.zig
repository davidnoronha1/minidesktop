const std = @import("std");
const Window = @import("aerogel").DesktopWindow;
const schema = @import("proxy_schema");

test "Aerogel's registration of a bar matches the proxy schema" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const rule: Window.Rule = .{ .widget = .{
        .anchor = &.{ .top, .left, .right },
        .width = 0,
        .height = 34,
        .exclusive = 34,
        .transparent = true,
        .popouts = true,
    } };
    const text = try rule.message(arena.allocator(), "md-bar-123");
    const Request = struct { op: []const u8, id: []const u8, widget: schema.Widget };
    const req = try std.json.parseFromSliceLeaky(Request, arena.allocator(), text, .{});
    try std.testing.expectEqualStrings("register", req.op);
    try std.testing.expectEqualStrings("md-bar-123", req.id);
    const bar = req.widget;
    try std.testing.expectEqualStrings("chrome-localhost__md-bar-123-Default", bar.app_id);
    try std.testing.expectEqualSlices(schema.Edge, &.{ .top, .left, .right }, bar.anchor);
    try std.testing.expectEqual(schema.Size{ .width = 0, .height = 34 }, bar.size);
    try std.testing.expectEqual(@as(i32, 34), bar.exclusive);
    try std.testing.expectEqualStrings("popout", bar.control.?);
    try std.testing.expectEqualStrings("010302", bar.keys[0].from);
    try std.testing.expectEqualStrings("00000000", bar.keys[0].to);
}
