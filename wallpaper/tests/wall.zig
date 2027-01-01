const std = @import("std");
const Picture = @import("../src/Picture.zig");
const Wall = @import("../src/Wall.zig");

test "a wallpaper comes back from its file the same" {
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const rgb = try arena.alloc(u8, 300 * 200 * 3);
    for (rgb, 0..) |*byte, i| byte.* = @truncate(i *% 31 / 7);
    const image: Picture = .{ .width = 300, .height = 200, .rgb = rgb };
    for ([_]Wall{
        .{},
        .{ .options = .{ .preset = .flowers, .flower = .tulip, .seed = 7 } },
        .{ .shader = "void main() {}\n", .options = .{ .fps = 5 } },
        .{ .image = image },
        .{ .image = image, .shader = "void main() {}\n" },
    }) |wall| {
        var file: std.Io.Writer.Allocating = try .initCapacity(arena, 4096);
        try wall.pack(arena, &file.writer);
        var reader: std.Io.Reader = .fixed(file.written());
        const back = try Wall.unpack(arena, &reader);
        try std.testing.expectEqualDeep(wall.options, back.options);
        try std.testing.expectEqualDeep(wall, back);
        try std.testing.expectEqual(try wall.hash(arena), try back.hash(arena));
    }
    try std.testing.expect(try (Wall{}).hash(arena) != try (Wall{ .options = .{ .fps = 5 } }).hash(arena));
}

test "a PPM with comments, and broken ones" {
    const picture = try Picture.parse("P6 # made by hand\n2 1\n# more\n255\nabcdef");
    try std.testing.expectEqualDeep(Picture{ .width = 2, .height = 1, .rgb = "abcdef" }, picture);
    try std.testing.expectError(error.PpmTooShort, Picture.parse("P6\n2 1\n255\nabcde"));
    try std.testing.expectError(error.PpmSize, Picture.parse("P6\n99999 99999\n255\n"));
    try std.testing.expectError(error.NotPpm, Picture.parse("P6"));
    try std.testing.expectError(error.NotPpm, Picture.parse("\x89PNG"));
}
