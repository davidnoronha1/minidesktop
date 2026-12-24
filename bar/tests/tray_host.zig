const std = @import("std");
const Host = @import("../src/tray/host.zig").Host;
const Item = @import("../src/tray/item.zig").Item;

test "writeJson writes what the page expects" {
    const alloc = std.testing.allocator;
    var host: Host = .{
        .allocator = alloc,
        .icons = undefined,
        .conn = undefined,
        .name = try alloc.dupeSentinel(u8, "host", 0),
        .watcher = .{ .allocator = alloc, .conn = undefined },
    };
    defer host.deinit();
    const it: Item = .{
        .arena = .init(alloc),
        .id = ":1.42/org/example/sni",
        .at = .{ .dest = ":1.42", .path = "/org/example/sni" },
        .owner = ":1.42",
        .shown_arena = .init(alloc),
        .shown = .{ .title = "Example", .tooltip = "Example — Ready", .icon = "data:,", .status = .NeedsAttention, .menu_only = true },
        .loaded = true,
    };
    try host.items.append(alloc, it);

    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    var s: std.json.Stringify = .{ .writer = &out.writer };
    try host.writeJson(&s);
    try std.testing.expectEqualStrings(
        \\[{"id":":1.42/org/example/sni","title":"Example","tooltip":"Example — Ready","icon":"data:,","status":"NeedsAttention","menuOnly":true,"hasMenu":false,"menu":null}]
    , out.written());
}
