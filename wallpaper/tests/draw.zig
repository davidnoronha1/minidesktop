const std = @import("std");
const Automaton = @import("../src/Automaton.zig");
const Canvas = @import("../src/Canvas.zig");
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
        for ([_][2]u32{ .{ 1, 1 }, .{ 7, 3 }, .{ 160, 90 } }) |size| {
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

test "flowers make room for the mouse, and grow back" {
    const width = 320;
    const height = 180;
    var drawing: Drawing = .{ .options = .{ .preset = .flowers, .seed = 7, .hole = 40 } };
    defer drawing.deinit();
    var buffers: [2][width * height]u32 = undefined;
    var full: [width * height]u32 = undefined;
    var untouched: [width * height]u32 = undefined;
    var canvas: Canvas = .{ .pixels = &buffers[0], .width = width, .height = height, .stride = width, .seconds = 0 };
    try std.testing.expect(try drawing.draw(canvas) == .still);
    untouched = buffers[0];

    var changed: [4]u32 = undefined;
    canvas.changed = &changed;
    const last = for (1..600) |i| {
        const before = &buffers[(i - 1) % 2];
        canvas.pixels = &buffers[i % 2];
        canvas.age = if (i == 1) 0 else 2;
        canvas.seconds = @as(f64, @floatFromInt(i)) / 60;
        // Stands still at the end, while the last flowers make room.
        const step: f32 = @floatFromInt(@min(i, 40));
        canvas.pointer = if (i < 60) .{ step * 5, 20 + step * 2 } else null;
        changed = .{ 0, 0, width, height };
        const next = try drawing.draw(canvas);

        // Painting only what changed leaves the same picture as painting all of it. An odd number, for both buffers.
        if (i % 9 == 0) {
            var whole = canvas;
            whole.pixels = &full;
            whole.age = 0;
            try drawing.flowers.garden.?.draw(whole);
            try std.testing.expectEqualSlices(u32, &full, canvas.pixels);
        }
        for (canvas.pixels, before, 0..) |now, was, at| {
            const x = at % width;
            const y = at / width;
            if (now != was) try std.testing.expect(x >= changed[0] and y >= changed[1] and x < changed[2] and y < changed[3]);
        }
        if (i == 59) {
            const x: usize = @trunc(canvas.pointer.?[0]);
            const y: usize = @trunc(canvas.pointer.?[1]);
            for (y - 20..y + 20) |line| for (canvas.row(line)[x - 20 .. x + 20]) |pixel| try std.testing.expectEqual(0x11111b, pixel);
        }
        if (next == .still) break i;
    } else return error.NeverStill;
    try std.testing.expect(last > 60);
    try std.testing.expectEqualSlices(u32, &untouched, &buffers[last % 2]);
}

test "every generation matches a plain one-cell-at-a-time version" {
    var prng: std.Random.DefaultPrng = .init(1);
    // Narrower than a vector, one off either side of its multiples, and wide.
    for ([_][2]usize{ .{ 3, 3 }, .{ 15, 9 }, .{ 32, 7 }, .{ 65, 20 }, .{ 100, 33 } }) |size| {
        const columns, const rows = size;
        var a: Automaton = try .init(alloc, columns, rows);
        defer a.deinit(alloc);
        a.scatter(prng.random(), 0, 0, columns, rows);
        // Also where the circle is partly or all outside.
        for ([_]f32{ -50, 0, 7.5, 200 }) |at| a.clear(prng.random(), at, at, 5);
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
