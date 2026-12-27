const std = @import("std");
const Automaton = @import("../src/Automaton.zig");
const Drawing = @import("../src/draw.zig").Drawing;
const Options = @import("../src/draw.zig").Options;

const alloc = std.testing.allocator;
const life: Automaton.Rule = .{ .born = &.{3}, .survives = &.{ 2, 3 } };

test "draw fills any size, through size changes, and stays inside it" {
    const untouched = 0xdeadbeef;
    for ([_]u16{ 0, 1, 3, 4, 500 }) |px| {
        var drawing: Drawing = .{ .options = .{ .px = px } };
        defer drawing.deinit();
        for ([_][2]u32{ .{ 1, 1 }, .{ 7, 3 }, .{ 16, 2 }, .{ 333, 211 }, .{ 1080, 1920 } }) |size| {
            const width, const height = size;
            const stride = width + 5;
            // One guard row.
            const pixels = try alloc.alloc(u32, stride * (height + 1));
            defer alloc.free(pixels);
            @memset(pixels, untouched);
            _ = try drawing.draw(.{ .pixels = pixels[0 .. stride * height], .width = width, .height = height, .stride = stride, .seconds = 0 });
            for (pixels, 0..) |pixel, i| {
                const inside = i % stride < width and i / stride < height;
                try std.testing.expect(if (inside) pixel <= 0xffffff else pixel == untouched);
            }
        }
    }
}

test "flowers fill any size, and a seed always grows the same" {
    for (std.enums.values(@FieldType(Options, "flower"))) |flower| {
        for ([_][2]u32{ .{ 1, 1 }, .{ 7, 3 }, .{ 3, 700 }, .{ 640, 360 } }) |size| {
            const width, const height = size;
            const stride = width + 5;
            var pictures: [2][]u32 = undefined;
            for (&pictures) |*pixels| {
                pixels.* = try alloc.alloc(u32, stride * (height + 1));
                @memset(pixels.*, 0xdeadbeef);
                var drawing: Drawing = .{ .options = .{ .preset = .flowers, .flower = flower, .seed = 7 } };
                defer drawing.deinit();
                const next = try drawing.draw(.{ .pixels = pixels.*[0 .. stride * height], .width = width, .height = height, .stride = stride, .seconds = 0 });
                try std.testing.expect(next == .still);
            }
            defer for (pictures) |pixels| alloc.free(pixels);
            for (pictures[0], 0..) |pixel, i| {
                const inside = i % stride < width and i / stride < height;
                try std.testing.expect(if (inside) pixel <= 0xffffff else pixel == 0xdeadbeef);
            }
            try std.testing.expectEqualSlices(u32, pictures[0], pictures[1]);
        }
    }
}

test "every generation matches a plain one-cell-at-a-time version" {
    var prng: std.Random.DefaultPrng = .init(1);
    // Narrower than a vector, one off either side of its multiples, and wide.
    for ([_][2]usize{ .{ 3, 3 }, .{ 15, 9 }, .{ 32, 7 }, .{ 65, 20 }, .{ 100, 33 } }) |size| {
        const columns, const rows = size;
        var a: Automaton = try .init(alloc, columns, rows);
        defer a.deinit(alloc);
        a.scatter(prng.random(), 0, 0, columns, rows);
        const expected = try alloc.alloc(bool, columns * rows);
        defer alloc.free(expected);
        for (0..20) |_| {
            for (expected, 0..) |*lives, i| {
                const x = i % columns;
                const y = i / columns;
                var count: usize = 0;
                for ([_]usize{ rows - 1, 0, 1 }) |dy| for ([_]usize{ columns - 1, 0, 1 }) |dx| {
                    if (dx == 0 and dy == 0) continue;
                    count += @intFromBool(a.row((y + dy) % rows)[(x + dx) % columns] == Automaton.alive);
                };
                lives.* = count == 3 or (count == 2 and a.row(y)[x] == Automaton.alive);
            }
            a.step(life, 1);
            for (expected, 0..) |lives, i| {
                try std.testing.expectEqual(lives, a.row(i / columns)[i % columns] == Automaton.alive);
            }
        }
    }
}
