const std = @import("std");
const Canvas = @import("../src/Canvas.zig");
const Flowers = @import("../src/Flowers.zig");
const Options = @import("../src/Options.zig");

const alloc = std.testing.allocator;

test "flowers fill any size, and a seed always grows the same" {
    for (std.enums.values(@FieldType(Options, "flower"))) |flower| {
        for ([_][2]u32{ .{ 1, 1 }, .{ 7, 3 }, .{ 160, 90 } }) |size| {
            const width, const height = size;
            const stride = width + 5;
            var pictures: [2][]u32 = undefined;
            for (&pictures) |*pixels| {
                pixels.* = try alloc.alloc(u32, stride * (height + 1));
                @memset(pixels.*, 0xdeadbeef);
                var flowers: Flowers = .{};
                defer flowers.deinit();
                const next = try flowers.draw(.{ .flower = flower, .seed = 7 }, .{ .pixels = pixels.*[0 .. stride * height], .width = width, .height = height, .stride = stride, .seconds = 0 });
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

test "flowers make room for the mouse, and others grow back" {
    const width = 320;
    const height = 180;
    const options: Options = .{ .seed = 7, .hole = 40 };
    var flowers: Flowers = .{};
    defer flowers.deinit();
    var buffers: [2][width * height]u32 = undefined;
    var full: [width * height]u32 = undefined;
    var canvas: Canvas = .{ .pixels = &buffers[0], .width = width, .height = height, .stride = width, .seconds = 0 };
    try std.testing.expect(try flowers.draw(options, canvas) == .still);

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
        const next = try flowers.draw(options, canvas);

        // Painting only what changed leaves the same picture as painting all of it. An odd number, for both buffers.
        if (i % 9 == 0) {
            var whole = canvas;
            whole.pixels = &full;
            whole.age = 0;
            try flowers.garden.?.draw(whole);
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
            for (y - 20..y + 20) |line| for (canvas.row(line)[x - 20 .. x + 20]) |pixel| try std.testing.expectEqual(Flowers.background, pixel);
        }
        if (next == .still) break i;
    } else return error.NeverStill;
    try std.testing.expect(last > 60);
    const garden = flowers.garden.?;
    for (garden.vines) |vine| for (vine.there) |there| try std.testing.expect(there);
    for (garden.leaves) |plant| try std.testing.expectEqual(1, plant.grown);
    for (garden.flowers) |plant| try std.testing.expectEqual(1, plant.grown);
}
