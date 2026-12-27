//! The flowers preset: vines, leaves and flowers that fill the screen. A still picture.
//! After the sketch `ornalt` in https://github.com/LingDong-/dither-sketches.

const std = @import("std");
const Canvas = @import("Canvas.zig");
const Options = @import("draw.zig").Options;
const types = @import("flowers/types.zig");
const layout = @import("flowers/layout.zig");
const shapes = @import("flowers/shapes.zig");
const Painter = @import("flowers/paint.zig").Painter;
const Flowers = @This();

/// Kept, so that a screen that changes size gets a garden like the one it had.
seed: ?u64 = null,

/// How much garden there is, in square units, whatever the screen's shape. More of it is smaller.
const garden = 1280 * 720;

const Kind = types.Kind;
const kinds = std.enums.values(Kind);

const background = 0x11111b;
const outline = background;
const vine = 0xe6cc99;

const Colors = struct { flower: u32, leaf: u32 };
const colors: std.enums.EnumArray(Kind, Colors) = .init(.{
    .peony = .{ .flower = 0xff8066, .leaf = 0xb3e6cc },
    .daisy = .{ .flower = 0xffcc66, .leaf = 0x99b380 },
    .rose = .{ .flower = 0xffb3cc, .leaf = 0x99e6cc },
    .tulip = .{ .flower = 0xf38ba8, .leaf = 0xa6d189 },
    .bellflower = .{ .flower = 0xb4a0f5, .leaf = 0x94cfb4 },
    .sunflower = .{ .flower = 0xf9c846, .leaf = 0xa3c585 },
});

/// `mixed`, or one kind for the whole screen.
pub const Choice = enum { mixed, peony, daisy, rose, tulip, bellflower, sunflower };

pub fn draw(f: *Flowers, options: Options, canvas: Canvas) !Canvas.Next {
    if (f.seed == null) f.seed = if (options.seed != 0) options.seed else @bitCast(canvas.seconds);
    var prng: std.Random.DefaultPrng = .init(f.seed.?);
    const random = prng.random();
    var arena_state: std.heap.ArenaAllocator = .init(std.heap.smp_allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const width: f32 = @floatFromInt(canvas.width);
    const height: f32 = @floatFromInt(canvas.height);
    const scale = @sqrt(width * height / garden);
    const all = try layout.grow(arena, random, width / scale, height / scale);

    // Each kind has its own colours, so a mixed garden is one part per kind.
    var parts: std.enums.EnumArray(Kind, types.Shapes) = undefined;
    const only: ?Kind = std.meta.stringToEnum(Kind, @tagName(options.flower));
    const flowers = try split(types.Layout.Flower, arena, random, only, all.flowers);
    const buds = try split(types.Layout.Bud, arena, random, only, all.buds);
    const leaves = try split(types.Layout.Leaf, arena, random, only, all.leaves);
    const gaps = try split(types.Point, arena, random, only, all.gaps);
    for (kinds) |kind| {
        parts.set(kind, try shapes.make(arena, random, .{
            .vines = &.{},
            .flowers = flowers.get(kind),
            .buds = buds.get(kind),
            .leaves = leaves.get(kind),
            .gaps = gaps.get(kind),
        }, kind));
    }

    var painter: Painter = .{ .canvas = canvas, .scale = scale, .arena = arena };
    painter.background(background);
    for (kinds) |kind| try paint(&painter, parts.get(kind).leaves, colors.get(kind).leaf);
    for (kinds) |kind| {
        for (parts.get(kind).veins) |line| try painter.stroke(line, false, 1.5, outline);
    }
    for (all.vines) |line| try painter.stroke(line, false, 6, outline);
    for (all.vines) |line| try painter.stroke(line, false, 3, vine);
    for (kinds) |kind| try paint(&painter, parts.get(kind).flowers, colors.get(kind).flower);
    for (kinds) |kind| try paint(&painter, parts.get(kind).buds, colors.get(kind).leaf);
    return .still;
}

fn paint(painter: *Painter, outlines: []const []const types.Point, color: u32) !void {
    for (outlines) |points| {
        try painter.fill(points, color);
        try painter.stroke(points, true, 1.5, outline);
    }
}

/// `items` by kind: all of them in `only`, or each in a random one.
fn split(T: type, arena: std.mem.Allocator, random: std.Random, only: ?Kind, items: []const T) !std.enums.EnumArray(Kind, []const T) {
    var lists: std.enums.EnumArray(Kind, std.ArrayList(T)) = .initFill(.empty);
    for (items) |item| try lists.getPtr(only orelse random.enumValue(Kind)).append(arena, item);
    var parts: std.enums.EnumArray(Kind, []const T) = undefined;
    for (kinds) |kind| parts.set(kind, lists.get(kind).items);
    return parts;
}
