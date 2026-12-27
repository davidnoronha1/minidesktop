//! The flowers preset: vines, leaves and flowers that fill the screen, except around the mouse. Where
//! that has been, others grow. A still picture otherwise.
//! After the sketch `ornalt` in https://github.com/LingDong-/dither-sketches.

const std = @import("std");
const Canvas = @import("Canvas.zig");
const Options = @import("Options.zig");
const types = @import("flowers/types.zig");
const layout = @import("flowers/layout.zig");
const shapes = @import("flowers/shapes.zig");
const paint = @import("flowers/paint.zig");
const Point = types.Point;
const Flowers = @This();

/// Kept, so that a screen that changes size gets a garden like the one it had.
seed: ?u64 = null,
arena: std.heap.ArenaAllocator = .init(std.heap.smp_allocator),
garden: ?Garden = null,

/// How much garden there is, in square units, whatever the screen's shape. More of it is smaller.
const garden_size = 1280 * 720;

const Kind = types.Kind;
const kinds = std.enums.values(Kind);

/// The colors are pastels, so that none stands out.
pub const background = 0x1e1e2e;
const outline_color = background;
const vine_color = 0xe4d8c0;
/// In units, as everything about the garden.
const vine_width = 3;
const outline_width = 6;

const Colors = struct { flower: u32, center: u32, leaf: u32 };
const colors: std.enums.EnumArray(Kind, Colors) = .init(.{
    .peony = .{ .flower = 0xffb8a8, .center = 0xffe2c4, .leaf = 0xb8e0c8 },
    .daisy = .{ .flower = 0xfde4a8, .center = 0xffc99a, .leaf = 0xc0d8b0 },
    .rose = .{ .flower = 0xffcadc, .center = 0xfff0c9, .leaf = 0xb5ead7 },
    .tulip = .{ .flower = 0xf8b4c8, .center = 0xfde4a8, .leaf = 0xc8e6ba },
    .bellflower = .{ .flower = 0xcfbaf8, .center = 0xfde4a8, .leaf = 0xb5dccb },
    .sunflower = .{ .flower = 0xfbdf94, .center = 0xd9b69a, .leaf = 0xc8deac },
    .poppy = .{ .flower = 0xffafb0, .center = 0xcbb8e8, .leaf = 0xbcd8ac },
    .cosmos = .{ .flower = 0xefc4f0, .center = 0xfde4a8, .leaf = 0xb8e4d2 },
    .lily = .{ .flower = 0xfff0dc, .center = 0xffc6a8, .leaf = 0xb8deb2 },
    .lotus = .{ .flower = 0xf9cfe4, .center = 0xfde4a8, .leaf = 0xacdeca },
    .cornflower = .{ .flower = 0xabc6fb, .center = 0xdccbfa, .leaf = 0xb6d4c6 },
    .hydrangea = .{ .flower = 0xb6dcf8, .center = 0xf4f6ff, .leaf = 0xb2dcba },
    .hibiscus = .{ .flower = 0xffa9b8, .center = 0xfde4a8, .leaf = 0xb4dcb4 },
    .dahlia = .{ .flower = 0xffc09f, .center = 0xfff0c9, .leaf = 0xb8d8b0 },
    .pansy = .{ .flower = 0xc3b1f3, .center = 0x6f62a8, .leaf = 0xb9e0c0 },
    .anemone = .{ .flower = 0xc9d6ff, .center = 0x7d78b0, .leaf = 0xb4d8c4 },
    .plumeria = .{ .flower = 0xfff4d6, .center = 0xffd08f, .leaf = 0xa8dcc0 },
    .daffodil = .{ .flower = 0xfff0a8, .center = 0xffc48c, .leaf = 0xb9dcaa },
    .iris = .{ .flower = 0xb3b4f6, .center = 0xfde4a8, .leaf = 0xaccfc0 },
    .lavender = .{ .flower = 0xc9b6f2, .center = 0xf1e8ff, .leaf = 0xb8d4be },
    .thistle = .{ .flower = 0xe0b0ec, .center = 0xf6dcff, .leaf = 0xb2d2b8 },
    .dandelion = .{ .flower = 0xf1f2f8, .center = 0xd9c3a5, .leaf = 0xc0dca8 },
    .fuchsia = .{ .flower = 0xffa8cb, .center = 0xc7b0f5, .leaf = 0xb0dcbc },
    .snowdrop = .{ .flower = 0xf4f6ff, .center = 0xc0e8b8, .leaf = 0xa6d8b4 },
});

/// How long plants take to grow back and to make room, in seconds.
const grow_time = 0.7;
const shrink_time = 0.12;
/// They wait for the vines first, in the same measure as `Plant.grown`.
const delay = 0.4;
/// Points of a vine that grow back per second, at each end. There are about 20 between two bends.
const vine_speed = 150;
const pictures_per_second = 60;

/// Something that grows out of a vine at `root`.
const Plant = struct {
    /// Where it grows: a layout of only this one.
    part: types.Layout,
    /// Of its shapes, which are replaced by others each time it is gone.
    arena: std.heap.ArenaAllocator,
    kind: Kind,
    shapes: types.Shapes,
    root: Point,
    size: f32,
    low: Point,
    high: Point,
    /// 0 is gone and 1 is all of it. Below 0 it waits.
    grown: f32 = 1,

    /// `size` is how much of its place it fills.
    fn init(part: types.Layout, root: Point, size: f32, random: std.Random, only: ?Kind) !Plant {
        var plant: Plant = .{
            .part = part,
            .size = size,
            .arena = .init(std.heap.smp_allocator),
            .kind = only orelse random.enumValue(Kind),
            .shapes = undefined,
            .root = root,
            .low = undefined,
            .high = undefined,
        };
        errdefer plant.arena.deinit();
        try plant.shape(random);
        return plant;
    }

    /// Another of its kind, or of another kind in a mixed garden.
    fn renew(plant: *Plant, random: std.Random, only: ?Kind) !void {
        const other = random.intRangeLessThan(usize, 1, kinds.len);
        if (only == null) plant.kind = kinds[(@backingInt(plant.kind) + other) % kinds.len];
        _ = plant.arena.reset(.retain_capacity);
        try plant.shape(random);
    }

    fn shape(plant: *Plant, random: std.Random) !void {
        plant.shapes = try shapes.make(plant.arena.allocator(), random, plant.part, plant.kind);
        const low, const high = bounds(&.{ plant.shapes.leaves, plant.shapes.flowers, plant.shapes.centers, plant.shapes.buds });
        // At least its root: a cell may be too small for any shape.
        plant.low = plant.root + (@min(plant.root, low) - plant.root) * splat(plant.size) - splat(1);
        plant.high = plant.root + (@max(plant.root, high) - plant.root) * splat(plant.size) + splat(1);
    }
};

const Vine = struct {
    points: []const Point,
    /// Which of the points there is a vine at.
    there: []bool,
    low: Point,
    high: Point,
};

const Garden = struct {
    width: u32,
    height: u32,
    /// Pixels per unit. The rest is in units.
    scale: f32,
    /// How much of its place in the pattern everything fills. Less leaves more space between.
    fill: f32,
    random: std.Random.DefaultPrng,
    only: ?Kind,
    /// Leaves are under the vines.
    leaves: []Plant,
    vines: []Vine,
    flowers: []Plant,
    /// What the last picture changed, and the one before that.
    changed: [2]paint.Tiles,
    /// The hole's, which opens and closes.
    center: Point = .{ 0, 0 },
    radius: f32 = 0,
    /// Parts of a point that vines have yet to grow.
    vine_growth: f32 = 0,
    seconds: f64 = 0,
    painter: paint.Painter,
    outline: std.ArrayList(Point) = .empty,

    fn init(arena: std.mem.Allocator, seed: u64, only: ?Kind, spacing: f32, canvas: Canvas) !Garden {
        var prng: std.Random.DefaultPrng = .init(seed);
        const random = prng.random();
        const width: f32 = @floatFromInt(canvas.width);
        const height: f32 = @floatFromInt(canvas.height);
        // A larger pattern, with everything in it smaller by as much.
        const scale = @sqrt(width * height / garden_size) * spacing;
        const fill = 1 / spacing;
        const plan = try layout.grow(arena, random, width / scale, height / scale);

        const leaves = try arena.alloc(Plant, plan.leaves.len);
        for (leaves, plan.leaves, 0..) |*plant, leaf, i| {
            plant.* = try .init(.{ .leaves = plan.leaves[i..][0..1] }, (leaf.a + leaf.b) / splat(2), fill, random, only);
        }
        var flowers: std.ArrayList(Plant) = .empty;
        for (plan.flowers, 0..) |flower, i| try flowers.append(arena, try .init(.{ .flowers = plan.flowers[i..][0..1] }, flower.center, fill, random, only));
        for (plan.gaps, 0..) |gap, i| try flowers.append(arena, try .init(.{ .gaps = plan.gaps[i..][0..1] }, gap, fill, random, only));
        for (plan.buds, 0..) |bud, i| try flowers.append(arena, try .init(.{ .buds = plan.buds[i..][0..1] }, bud.center, fill, random, only));

        const vines = try arena.alloc(Vine, plan.vines.len);
        for (vines, plan.vines) |*vine, points| {
            const there = try arena.alloc(bool, points.len);
            @memset(there, true);
            const low, const high = bounds(&.{&.{points}});
            vine.* = .{ .points = points, .there = there, .low = low - splat(outline_width), .high = high + splat(outline_width) };
        }
        return .{
            .width = canvas.width,
            .height = canvas.height,
            .scale = scale,
            .fill = fill,
            .random = prng,
            .only = only,
            .leaves = leaves,
            .vines = vines,
            .flowers = flowers.items,
            .changed = .{ try .init(arena, canvas.width, canvas.height), try .init(arena, canvas.width, canvas.height) },
            .painter = .{ .canvas = canvas, .scale = scale, .arena = arena },
        };
    }

    /// Moves the hole and lets everything grow or make room. Returns whether there is more to come.
    fn animate(g: *Garden, pointer: ?Point, hole: f32, seconds: f64) !bool {
        // Nothing moved while it was still.
        const passed: f32 = @floatCast(@min(seconds - g.seconds, 0.05));
        g.seconds = seconds;
        std.mem.swap(paint.Tiles, &g.changed[0], &g.changed[1]);
        @memset(g.changed[0].marks, false);

        if (pointer) |at| g.center = at;
        const open = if (pointer == null) 0 else hole;
        const step = hole * passed / shrink_time;
        g.radius = std.math.clamp(open, g.radius - step, g.radius + step);
        var more = g.radius != open;

        for ([_][]Plant{ g.leaves, g.flowers }) |plants| for (plants) |*plant| {
            const size = length(plant.high - plant.low) / 2;
            const away = length((plant.low + plant.high) / splat(2) - g.center) - g.radius;
            // Smaller the closer it is, until it is gone when a third of it would be in the hole.
            const room = if (g.radius == 0) 1 else std.math.clamp((away - size * 0.3) / (size * 0.7), 0, 1);
            const goal = if (room == 0) -delay else room;
            if (plant.grown == goal) continue;
            const visible = plant.grown > 0;
            plant.grown = if (plant.grown < goal) @min(goal, plant.grown + passed / grow_time) else @max(goal, plant.grown - passed / shrink_time);
            if (visible or plant.grown > 0) g.mark(plant.low, plant.high);
            if (plant.grown != goal) more = true;
            if (plant.grown == -delay) try plant.renew(g.random.random(), g.only);
        };

        g.vine_growth += vine_speed * passed;
        const steps: usize = @trunc(g.vine_growth);
        g.vine_growth -= @floatFromInt(steps);
        for (g.vines) |vine| {
            if (g.radius > 0 and length(g.center - @min(@max(g.center, vine.low), vine.high)) < g.radius) {
                for (vine.points, vine.there, 0..) |point, *there, i| {
                    if (!there.* or g.hasRoom(point)) continue;
                    there.* = false;
                    g.markVine(vine, i);
                }
            }
            if (std.mem.findScalar(bool, vine.there, false) == null) continue;
            for (0..steps) |_| {
                // Backwards and then forwards, so that a point that just grew doesn't count as an end yet.
                var i = vine.points.len;
                while (i > 0) {
                    i -= 1;
                    if (i == 0 or vine.there[i - 1]) g.growVine(vine, i);
                }
                for (0..vine.points.len - 1) |k| if (vine.there[k + 1]) g.growVine(vine, k);
            }
            for (vine.points, vine.there) |point, there| {
                if (!there and g.hasRoom(point)) more = true;
            }
        }
        return more;
    }

    fn hasRoom(g: *const Garden, point: Point) bool {
        return length(point - g.center) >= g.radius;
    }

    fn growVine(g: *Garden, vine: Vine, i: usize) void {
        if (vine.there[i] or !g.hasRoom(vine.points[i])) return;
        vine.there[i] = true;
        g.markVine(vine, i);
    }

    /// Also the lines to the points beside it.
    fn markVine(g: *Garden, vine: Vine, i: usize) void {
        const low, const high = bounds(&.{&.{vine.points[i -| 1..@min(i + 2, vine.points.len)]}});
        g.mark(low - splat(outline_width), high + splat(outline_width));
    }

    fn mark(g: *Garden, low: Point, high: Point) void {
        g.changed[0].mark(low * splat(g.scale) - splat(1), high * splat(g.scale) + splat(1));
    }

    pub fn draw(g: *Garden, canvas: Canvas) !void {
        g.painter.canvas = canvas;
        g.painter.tiles = switch (canvas.age) {
            1 => g.changed[0],
            2 => both: {
                // Not needed again: the next picture is one further away.
                for (g.changed[1].marks, g.changed[0].marks) |*older, newer| older.* = older.* or newer;
                break :both g.changed[1];
            },
            else => null,
        };
        g.painter.background(background);
        for (g.leaves) |plant| try g.paintPlant(plant);
        for ([_]f32{ outline_width, vine_width }, [_]u32{ outline_color, vine_color }) |width, color| {
            for (g.vines) |vine| {
                var i: usize = 0;
                while (std.mem.findScalarPos(bool, vine.there, i, true)) |start| {
                    i = std.mem.findScalarPos(bool, vine.there, start, false) orelse vine.points.len;
                    try g.painter.stroke(vine.points[start..i], false, width * g.fill, color);
                }
            }
        }
        for (g.flowers) |plant| try g.paintPlant(plant);
    }

    fn paintPlant(g: *Garden, plant: Plant) !void {
        if (plant.grown <= 0) return;
        const paints = colors.get(plant.kind);
        // Starts and ends slowly.
        const size = plant.size * plant.grown * plant.grown * (3 - 2 * plant.grown);
        for ([_][]const []const Point{ plant.shapes.leaves, plant.shapes.veins, plant.shapes.flowers, plant.shapes.centers, plant.shapes.buds }, 0..) |lines, kind| {
            for (lines) |line| {
                g.outline.clearRetainingCapacity();
                for (line) |point| try g.outline.append(g.painter.arena, plant.root + (point - plant.root) * splat(size));
                const veins = kind == 1;
                if (!veins) try g.painter.fill(g.outline.items, switch (kind) {
                    2 => paints.flower,
                    3 => paints.center,
                    else => paints.leaf,
                });
                try g.painter.stroke(g.outline.items, !veins, 1.5 * size, outline_color);
            }
        }
    }
};

/// `mixed`, or one kind for the whole screen.
pub const Choice = enum { mixed, peony, daisy, rose, tulip, bellflower, sunflower, poppy, cosmos, lily, lotus, cornflower, hydrangea, hibiscus, dahlia, pansy, anemone, plumeria, daffodil, iris, lavender, thistle, dandelion, fuchsia, snowdrop };

pub fn draw(f: *Flowers, options: Options, canvas: Canvas) !Canvas.Next {
    if (f.garden) |g| {
        if (g.width != canvas.width or g.height != canvas.height) f.deinit();
    }
    var fresh = canvas;
    if (f.garden == null) {
        if (f.seed == null) f.seed = if (options.seed != 0) options.seed else @bitCast(canvas.seconds);
        const only = std.meta.stringToEnum(Kind, @tagName(options.flower));
        f.garden = try .init(f.arena.allocator(), f.seed.?, only, @as(f32, @floatFromInt(@max(options.spacing, 10))) / 100, canvas);
        fresh.age = 0;
    }
    const g = &f.garden.?;
    const pointer: ?Point = if (canvas.pointer) |at| @as(Point, at) / splat(g.scale) else null;
    const more = try g.animate(pointer, @as(f32, @floatFromInt(options.hole)) / g.scale, canvas.seconds);
    try g.draw(fresh);
    if (fresh.age != 0) {
        if (canvas.changed) |changed| changed.* = g.changed[0].bounds(canvas.width, canvas.height);
    }
    // Without a hole it's never drawn again.
    if (options.hole == 0) f.deinit();
    return if (more) .{ .after = 1.0 / @as(f64, pictures_per_second) } else .still;
}

pub fn deinit(f: *Flowers) void {
    if (f.garden) |g| for ([_][]Plant{ g.leaves, g.flowers }) |plants| for (plants) |plant| plant.arena.deinit();
    _ = f.arena.reset(.free_all);
    f.garden = null;
}

/// The lowest and the highest coordinates.
fn bounds(groups: []const []const []const Point) [2]Point {
    var low = splat(std.math.inf(f32));
    var high = -low;
    for (groups) |lines| for (lines) |line| for (line) |point| {
        low = @min(low, point);
        high = @max(high, point);
    };
    return .{ low, high };
}

fn length(v: Point) f32 {
    return @sqrt(@reduce(.Add, v * v));
}

fn splat(v: f32) Point {
    return @splat(v);
}
