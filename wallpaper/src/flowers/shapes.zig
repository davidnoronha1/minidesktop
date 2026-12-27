//! Turns the plant's skeleton into outlines: petals, buds and leaves. Peony, daisy and rose are the
//! sketch's own three presets; the others are drawn the same way.

const std = @import("std");
const types = @import("types.zig");
const Point = types.Point;
const Layout = types.Layout;
const pi = std.math.pi;

/// Later shapes are painted over earlier ones.
pub fn make(arena: std.mem.Allocator, random: std.Random, layout: Layout, kind: types.Kind) !types.Shapes {
    var g: Garden = .{ .arena = arena, .random = random };
    for (layout.buds) |bud| switch (kind) {
        .peony, .sunflower, .lotus, .cornflower, .dahlia, .thistle, .dandelion, .pansy => try g.cappedBud(bud),
        .daisy, .bellflower, .cosmos, .lily, .plumeria, .lavender, .snowdrop, .fuchsia => try g.openBud(bud),
        .rose, .tulip, .poppy, .hydrangea, .hibiscus, .anemone, .daffodil, .iris => try g.wrappedBud(bud),
    };
    for (layout.leaves) |leaf| switch (kind) {
        .peony, .tulip, .lily, .lotus, .plumeria, .daffodil, .iris, .lavender, .snowdrop => try g.smoothLeaf(leaf),
        .daisy, .sunflower, .poppy, .cornflower, .hibiscus, .thistle, .dandelion, .dahlia => try g.jaggedLeaf(leaf),
        .rose, .bellflower, .cosmos, .hydrangea, .pansy, .anemone, .fuchsia => try g.lobedLeaf(leaf),
    };
    for (layout.flowers) |flower| {
        const radius = reach(flower);
        if (flower.cell.len < 3 or !(radius > 0.01)) continue;
        var f = flower;
        // Without a stem to face away from, it stands upright.
        if (length(f.center - f.stem) < radius * 0.1) f.stem = f.center + Point{ 0, radius * 0.5 };
        switch (kind) {
            .peony => try g.peony(f),
            .daisy => try g.daisy(f),
            .rose => try g.rose(f),
            .tulip => try g.tulip(f),
            .bellflower => try g.bellflower(f),
            .sunflower => try g.sunflower(f),
            .poppy => try g.poppy(f),
            .cosmos => try g.cosmos(f),
            .lily => try g.lily(f),
            .lotus => try g.lotus(f),
            .cornflower => try g.cornflower(f),
            .hydrangea => try g.hydrangea(f),
            .hibiscus => try g.hibiscus(f),
            .dahlia => try g.dahlia(f),
            .pansy => try g.pansy(f),
            .anemone => try g.anemone(f),
            .plumeria => try g.plumeria(f),
            .daffodil => try g.daffodil(f),
            .iris => try g.iris(f),
            .lavender => try g.lavender(f),
            .thistle => try g.thistle(f),
            .dandelion => try g.dandelion(f),
            .fuchsia => try g.fuchsia(f),
            .snowdrop => try g.snowdrop(f),
        }
    }
    for (layout.gaps) |gap| {
        const d = polar(random.float(f32) * 2 * pi, 8);
        try g.petal(gap - d, gap + d, turned(d) / splat(1.5));
    }
    return .{
        .leaves = g.leaves.items,
        .veins = g.veins.items,
        .flowers = g.flowers.items,
        .centers = g.centers.items,
        .buds = g.buds.items,
    };
}

const Line = std.ArrayList(Point);
const Lines = std.ArrayList([]const Point);

/// Points sampled from each curve.
const steps = 20;

const Garden = struct {
    arena: std.mem.Allocator,
    random: std.Random,
    leaves: Lines = .empty,
    veins: Lines = .empty,
    flowers: Lines = .empty,
    centers: Lines = .empty,
    buds: Lines = .empty,

    /// Leaves out what can't be painted.
    fn add(g: *Garden, lines: *Lines, line: []const Point) !void {
        for (line) |p| if (!std.math.isFinite(p[0]) or !std.math.isFinite(p[1])) return;
        try lines.append(g.arena, line);
    }

    /// Up to but not including the curve's end.
    fn curve(g: *Garden, line: *Line, c: [4]Point) !void {
        for (0..steps) |i| try line.append(g.arena, bezier(c, float(i) / steps));
    }

    /// From `from` to `to`, about as wide as `e` to each side of `to`.
    fn petal(g: *Garden, from: Point, to: Point, e: Point) !void {
        const neck = mix(from, to, 0.9);
        const low = mix(from, to, 0.3);
        var line: Line = .empty;
        try g.curve(&line, .{ from, low + e * splat(1.2), to + e, neck + e * splat(0.3) });
        try g.curve(&line, .{ neck + e * splat(0.3), to + e * splat(0.1), to - e * splat(0.1), neck - e * splat(0.3) });
        try g.curve(&line, .{ neck - e * splat(0.3), to - e, low - e * splat(1.2), from });
        try g.add(&g.flowers, line.items);
    }

    fn ellipse(g: *Garden, lines: *Lines, frame: Frame, center: Point, radii: Point, points: usize) !void {
        const line = try g.arena.alloc(Point, points);
        for (line, 0..) |*p, i| p.* = frame.at(center + polar(float(i) / float(points) * 2 * pi, 1) * radii);
        try g.add(lines, line);
    }

    /// Curves end to end: a start, then two control points and an end for each.
    fn outline(g: *Garden, lines: *Lines, frame: Frame, path: []const Point) !void {
        var line: Line = .empty;
        var i: usize = 0;
        while (i + 3 < path.len) : (i += 3) {
            var c: [4]Point = path[i..][0..4].*;
            for (&c) |*p| p.* = frame.at(p.*);
            try g.curve(&line, c);
        }
        try g.add(lines, line.items);
    }

    /// Stamens from `from`, their round heads scattered around `center`.
    fn stamens(g: *Garden, lines: *Lines, from: Point, center: Point, size: f32, count: usize) !void {
        for (0..count) |_| {
            const at = center + polar(g.random.float(f32) * 2 * pi, g.random.float(f32) * size);
            try g.stamen(lines, from, at, @min(3, size * 0.4));
        }
    }

    fn stamen(g: *Garden, lines: *Lines, from: Point, at: Point, head: f32) !void {
        const line = try g.arena.alloc(Point, 12);
        const facing = angle(at - from);
        for (line[1..11], 0..) |*p, i| p.* = at + polar((float(i) / 9 - 0.5) * pi * 1.6 + facing, head);
        line[0] = from;
        line[11] = from;
        try g.add(lines, line);
    }

    /// A fan of petals facing away from the stem.
    fn peony(g: *Garden, f: Layout.Flower) !void {
        const from = mix(f.stem, f.center, 0.3);
        const size = length(f.center - f.stem);
        const ahead = angle(f.center - f.stem);

        const rays = 32;
        var ends: Line = .empty;
        // Cells too shallow for the sketch's petals get shorter ones.
        for ([_]f32{ size, size * 0.4 }) |shortest| {
            ends.clearRetainingCapacity();
            for (0..rays) |i| {
                const end = ray(from, polar((float(i) / (rays - 1) - 0.5) * pi + ahead, 1), f.cell) orelse continue;
                if (length(end - from) > shortest) try ends.append(g.arena, end);
            }
            if (ends.items.len > 4) break;
        }
        const all = if (ends.items.len > 2) ends.items[1 .. ends.items.len - 1] else ends.items;
        const order = try g.arena.alloc(usize, all.len);
        for (order, 0..) |*o, i| o.* = i;
        g.random.shuffle(usize, order);

        const count = @min(all.len, 8);
        for (order[0..count], 0..) |index, i| {
            if (i == count / 2) try g.stamens(&g.flowers, from, f.center, size * 0.4, 8);
            const across = if (all.len > 1) float(index) / float(all.len - 1) else 0.5;
            const shorter: f32 = if (i > count / 2) 0.3 else 0.1;
            const to = mix(from, all[index], 1 - shorter - float(i) / float(count) * 0.1);
            const width = size * (@sin(across * pi) * 0.1 + 0.2);
            try g.petal(from, to, turned(direction(from, to)) * splat(width));
        }
    }

    fn daisy(g: *Garden, f: Layout.Flower) !void {
        const from = mix(f.stem, f.center, 0.9);
        const size = length(f.center - f.stem);
        const ends, const average = try g.around(from, size * 0.5, f.cell);
        for (ends) |end| {
            const d = direction(from, end);
            const to = from + d * splat(length(end - from) * 0.5 + average * 0.3);
            try g.petal(from, to, turned(d) * splat(average * 0.13));
        }
        try g.stamens(&g.centers, from, f.center, size * 0.3, 12);
    }

    /// Each petal is shorter than the one under it.
    fn rose(g: *Garden, f: Layout.Flower) !void {
        const from = mix(f.stem, f.center, 0.9);
        const size = length(f.center - f.stem);
        const ends, const average = try g.around(from, size * 0.5, f.cell);
        for (ends, 0..) |end, i| {
            const d = direction(from, end);
            const shrink = 1 - float(i) / float(ends.len) * 0.5;
            const long = (length(end - from) * 0.5 + average * 0.4) * shrink;
            try g.petal(from, from + d * splat(long), turned(d) * splat(long * 0.4));
        }
        try g.stamens(&g.centers, from, f.center, size * 0.3, 12);
    }

    /// Points on the cell's edge all around `from`, shuffled, and how far away they are on average.
    fn around(g: *Garden, from: Point, shortest: f32, cell: []const Point) !struct { []Point, f32 } {
        const rays = 12;
        var ends: Line = .empty;
        var sum: f32 = 0;
        for (0..rays) |i| {
            const jitter = g.random.float(f32) * 0.1 - 0.05;
            const end = ray(from, polar(float(i) / (rays - 1) * 2 * pi + jitter, 1), cell) orelse continue;
            const l = length(end - from);
            if (l <= shortest) continue;
            sum += l;
            try ends.append(g.arena, end);
        }
        g.random.shuffle(Point, ends.items);
        return .{ ends.items, sum / float(@max(1, ends.items.len)) };
    }

    /// A cup of two petals behind, two at the sides and one in front.
    fn tulip(g: *Garden, f: Layout.Flower) !void {
        const frame = sideways(f, 0.56);
        for ([_]Frame{ frame, frame.mirrored() }) |half| try g.outline(&g.flowers, half, &.{
            .{ 0, 0 },
            .{ 0.9, 0.2 },
            .{ 0.8, 0.7 },
            .{ 0.44, 0.97 },
            .{ 0, 0.8 },
            .{ -0.2, 0.3 },
            .{ 0, 0 },
        });
        for ([_]Frame{ frame, frame.mirrored() }) |half| try g.outline(&g.flowers, half, &.{
            .{ 0, 0 },
            .{ 0.9, -0.04 },
            .{ 1.15, 0.5 },
            .{ 0.95, 1 },
            .{ 0.6, 0.85 },
            .{ 0.1, 0.6 },
            .{ 0, 0 },
        });
        try g.outline(&g.flowers, frame, &.{
            .{ 0, 0 },
            .{ 0.8, 0.05 },
            .{ 0.7, 0.6 },
            .{ 0, 0.9 },
            .{ -0.7, 0.6 },
            .{ -0.8, 0.05 },
            .{ 0, 0 },
        });
    }

    /// A bell open away from the stem, with a flared rim.
    fn bellflower(g: *Garden, f: Layout.Flower) !void {
        const frame = sideways(f, 0.55);
        // The far side of the rim.
        for ([_]Frame{ frame, frame.mirrored() }) |half| try g.outline(&g.flowers, half, &.{
            .{ 0, 0.6 },
            .{ 0.5, 0.6 },
            .{ 0.8, 0.8 },
            .{ 0.55, 1 },
            .{ 0.3, 0.98 },
            .{ 0.1, 0.9 },
            .{ 0, 0.6 },
        });
        const head = length(frame.y) * 0.045;
        for ([_]Point{ .{ -0.24, 1 }, .{ 0.24, 1 }, .{ 0, 1.08 } }) |at| {
            try g.stamen(&g.flowers, frame.at(.{ 0, 0.5 }), frame.at(at), head);
        }
        try g.outline(&g.flowers, frame, &.{
            .{ 0, 0 },
            .{ 0.5, 0 },
            .{ 0.55, 0.2 },
            .{ 0.55, 0.42 },
            .{ 0.55, 0.62 },
            .{ 0.75, 0.75 },
            .{ 1, 0.8 },
            .{ 0.85, 0.93 },
            .{ 0.55, 0.92 },
            .{ 0.4, 0.8 },
            .{ 0.3, 0.92 },
            .{ 0.1, 0.96 },
            .{ 0, 0.98 },
            .{ -0.1, 0.96 },
            .{ -0.3, 0.92 },
            .{ -0.4, 0.8 },
            .{ -0.55, 0.92 },
            .{ -0.85, 0.93 },
            .{ -1, 0.8 },
            .{ -0.75, 0.75 },
            .{ -0.55, 0.62 },
            .{ -0.55, 0.42 },
            .{ -0.55, 0.2 },
            .{ -0.5, 0 },
            .{ 0, 0 },
        });
        // The ribs between its lobes.
        for ([_]Frame{ frame, frame.mirrored() }) |half| try g.outline(&g.flowers, half, &.{
            .{ 0.4, 0.8 },
            .{ 0.24, 0.6 },
            .{ 0.24, 0.35 },
            .{ 0.2, 0.15 },
            .{ 0.25, 0.35 },
            .{ 0.26, 0.6 },
            .{ 0.4, 0.8 },
        });
    }

    fn sunflower(g: *Garden, f: Layout.Flower) !void {
        _, const average = try g.around(f.center, 0, f.cell);
        const disc = average * 0.36;
        const count = 14;
        const start = g.random.float(f32) * 2 * pi;
        for ([_]f32{ 0.95, 0.82 }, 0..) |long, ring| for (0..count) |i| {
            const d = polar(start + (float(i) + float(ring) * 0.5) / count * 2 * pi, 1);
            const tall = (room(f, d) + average) / 2 * long - disc * 0.7;
            const petal_frame: Frame = .{
                .origin = f.center + d * splat(disc * 0.7),
                .x = turned(d) * splat(average * 0.13),
                .y = d * splat(tall),
            };
            try g.outline(&g.flowers, petal_frame, &.{
                .{ 0, 0 },
                .{ 1.3, 0.3 },
                .{ 1.1, 0.75 },
                .{ 0, 1 },
                .{ -1.1, 0.75 },
                .{ -1.3, 0.3 },
                .{ 0, 0 },
            });
        };
        const frame: Frame = .{ .origin = f.center, .x = .{ 1, 0 }, .y = .{ 0, 1 } };
        try g.ellipse(&g.centers, frame, .{ 0, 0 }, splat(disc), 32);
        // Seeds lie on a spiral, each a golden angle from the last.
        const seeds = 19;
        for (0..seeds) |i| {
            const at = polar(float(i) * 2.39996, disc * 0.86 * @sqrt((float(i) + 0.5) / seeds));
            try g.ellipse(&g.centers, frame, at, splat(disc * 0.1), 8);
        }
    }

    /// Two broad petals behind and two in front, around dark stamens.
    fn poppy(g: *Garden, f: Layout.Flower) !void {
        const average = try g.petals(f, 4, 0.62, 1, &.{
            .{ 0, 0 },
            .{ 0.5, 0.05 },
            .{ 1.15, 0.35 },
            .{ 1.1, 0.72 },
            .{ 1, 1 },
            .{ 0.55, 1.02 },
            .{ 0.3, 0.95 },
            .{ 0.15, 0.91 },
            .{ -0.1, 0.92 },
            .{ -0.3, 0.98 },
            .{ -0.6, 1.06 },
            .{ -1, 0.98 },
            .{ -1.1, 0.7 },
            .{ -1.15, 0.35 },
            .{ -0.5, 0.05 },
            .{ 0, 0 },
        });
        try g.stamens(&g.centers, f.center, f.center, average * 0.36, 14);
        try g.dot(f.center, average * 0.13);
    }

    /// Eight petals with ragged ends.
    fn cosmos(g: *Garden, f: Layout.Flower) !void {
        const average = try g.petals(f, 8, 0.36, 1, &.{
            .{ 0, 0 },
            .{ 0.7, 0.25 },
            .{ 1.1, 0.7 },
            .{ 0.75, 0.95 },
            .{ 0.5, 1.03 },
            .{ 0.4, 0.88 },
            .{ 0.25, 0.92 },
            .{ 0.1, 1.02 },
            .{ -0.1, 1.02 },
            .{ -0.25, 0.92 },
            .{ -0.4, 0.88 },
            .{ -0.5, 1.03 },
            .{ -0.75, 0.95 },
            .{ -1.1, 0.7 },
            .{ -0.7, 0.25 },
            .{ 0, 0 },
        });
        try g.dot(f.center, average * 0.2);
        for (0..7) |i| try g.dot(f.center + polar(float(i) * 2.39996, average * 0.15 * @sqrt((float(i) + 0.5) / 7)), average * 0.035);
    }

    /// Three pointed petals over three others, each with a line down its middle.
    fn lily(g: *Garden, f: Layout.Flower) !void {
        const start = g.random.float(f32) * 2 * pi;
        var average: f32 = 0;
        for ([_]f32{ 0, 0.5 }) |turn| {
            const from = start + turn * 2 * pi / 3;
            average = try g.petalsFrom(f, from, 3, 0.42, 1, &.{
                .{ 0, 0 },
                .{ 0.8, 0.15 },
                .{ 1.25, 0.65 },
                .{ 0, 1.03 },
                .{ -1.25, 0.65 },
                .{ -0.8, 0.15 },
                .{ 0, 0 },
            });
            _ = try g.petalsFrom(f, from, 3, 0.42, 1, &.{ .{ 0, 0.2 }, .{ 0.06, 0.4 }, .{ 0.06, 0.6 }, .{ 0, 0.75 }, .{ 0.06, 0.6 }, .{ 0.06, 0.4 }, .{ 0, 0.2 } });
        }
        for (0..6) |i| {
            const d = polar(start + (float(i) + 0.5) / 6 * 2 * pi, average * 0.42);
            try g.stamen(&g.centers, f.center, f.center + d, average * 0.055);
        }
    }

    /// Pointed petals fanned out over the stem, the middle ones in front.
    fn lotus(g: *Garden, f: Layout.Flower) !void {
        const frame = sideways(f, 0.75);
        for ([_]f32{ 0.95, 0.5, 0, 1.25, 0.72, 0.27 }, 0..) |lean, i| {
            const long: f32 = if (i < 3) 1 else 0.8;
            for ([_]Frame{ frame, frame.mirrored() }) |half| {
                const petal_frame: Frame = .{
                    .origin = frame.origin,
                    .x = (half.x * splat(@cos(lean)) - half.y * splat(@sin(lean) * 0.6)) * splat(0.34),
                    .y = (half.x * splat(@sin(lean)) + half.y * splat(@cos(lean))) * splat(long),
                };
                try g.outline(&g.flowers, petal_frame, &.{
                    .{ 0, 0 },
                    .{ 0.9, 0.2 },
                    .{ 1.2, 0.65 },
                    .{ 0, 1 },
                    .{ -1.2, 0.65 },
                    .{ -0.9, 0.2 },
                    .{ 0, 0 },
                });
                if (lean == 0) break;
            }
        }
    }

    /// Toothed trumpets, a small ring over a large one.
    fn cornflower(g: *Garden, f: Layout.Flower) !void {
        var average: f32 = 0;
        for ([_]usize{ 10, 7 }, [_]f32{ 1, 0.62 }) |count, long| {
            average = try g.petals(f, count, 0.27, long, &.{
                .{ 0, 0 },
                .{ 0.15, 0.3 },
                .{ 0.5, 0.6 },
                .{ 1, 0.92 },
                .{ 0.7, 0.88 },
                .{ 0.5, 0.82 },
                .{ 0.4, 0.78 },
                .{ 0.25, 0.85 },
                .{ 0.1, 0.95 },
                .{ 0, 1.03 },
                .{ -0.1, 0.95 },
                .{ -0.25, 0.85 },
                .{ -0.4, 0.78 },
                .{ -0.5, 0.82 },
                .{ -0.7, 0.88 },
                .{ -1, 0.92 },
                .{ -0.5, 0.6 },
                .{ -0.15, 0.3 },
                .{ 0, 0 },
            });
        }
        try g.stamens(&g.centers, f.center, f.center, average * 0.25, 9);
    }

    /// A ball of small flowers with four petals each.
    fn hydrangea(g: *Garden, f: Layout.Flower) !void {
        const small = 9;
        const average = averageRoom(f);
        for (0..small) |k| {
            // From the outside in, on a spiral as the sunflower's seeds.
            const i = small - 1 - k;
            const d = polar(float(i) * 2.39996, 1);
            const at = f.center + d * splat((room(f, d) + average) / 2 * 0.72 * @sqrt((float(i) + 0.3) / small));
            const size = average * 0.33;
            const start = g.random.float(f32) * pi;
            for (0..4) |n| {
                const out = polar(start + float(n) * pi / 2, 1);
                const petal_frame: Frame = .{ .origin = at + out * splat(size * 0.52), .x = out, .y = turned(out) };
                try g.ellipse(&g.flowers, petal_frame, .{ 0, 0 }, .{ size * 0.52, size * 0.46 }, 14);
            }
            try g.dot(at, size * 0.15);
        }
    }

    /// Five ruffled petals, and one long pistil.
    fn hibiscus(g: *Garden, f: Layout.Flower) !void {
        const average = try g.petals(f, 5, 0.55, 1, &.{
            .{ 0, 0 },
            .{ 0.5, 0.1 },
            .{ 1.15, 0.5 },
            .{ 1, 0.8 },
            .{ 0.9, 1 },
            .{ 0.7, 0.85 },
            .{ 0.5, 0.97 },
            .{ 0.3, 1.08 },
            .{ 0.15, 0.9 },
            .{ -0.1, 1 },
            .{ -0.4, 1.1 },
            .{ -0.5, 0.85 },
            .{ -0.8, 0.95 },
            .{ -1.15, 0.8 },
            .{ -0.9, 0.3 },
            .{ 0, 0 },
        });
        const d = polar(g.random.float(f32) * 2 * pi, average * 0.62);
        try g.stamen(&g.centers, f.center, f.center + d, average * 0.07);
        for ([_]f32{ 0.6, 0.78, 0.95 }) |along| for ([_]f32{ -0.13, 0.13 }) |side| {
            try g.dot(f.center + d * splat(along) + turned(d) * splat(side), average * 0.045);
        };
        try g.dot(f.center, average * 0.12);
    }

    /// Pointed petals in four rings, each over a larger one.
    fn dahlia(g: *Garden, f: Layout.Flower) !void {
        var average: f32 = 0;
        for ([_]usize{ 13, 11, 8, 5 }, [_]f32{ 1, 0.76, 0.52, 0.3 }) |count, long| {
            average = try g.petals(f, count, 0.23, long, &.{
                .{ 0, 0 },
                .{ 0.8, 0.3 },
                .{ 1.3, 0.75 },
                .{ 0, 1 },
                .{ -1.3, 0.75 },
                .{ -0.8, 0.3 },
                .{ 0, 0 },
            });
        }
        try g.dot(f.center, average * 0.09);
    }

    /// Two petals behind, two at the sides and a broad one below, with a face.
    fn pansy(g: *Garden, f: Layout.Flower) !void {
        const up = direction(f.stem, f.center);
        const size = averageRoom(f) * 0.95;
        const frame: Frame = .{ .origin = f.center, .x = turned(up) * splat(size), .y = up * splat(size) };
        for ([_]f32{ -1, 1 }) |side| try g.ellipse(&g.flowers, frame, .{ side * 0.36, 0.46 }, .{ 0.46, 0.46 }, 24);
        for ([_]f32{ -1, 1 }) |side| try g.ellipse(&g.flowers, frame, .{ side * 0.5, -0.12 }, .{ 0.44, 0.4 }, 24);
        try g.ellipse(&g.flowers, frame, .{ 0, -0.46 }, .{ 0.56, 0.46 }, 24);
        for ([_]f32{ -1, 1 }) |side| try g.ellipse(&g.centers, frame, .{ side * 0.3, -0.06 }, .{ 0.2, 0.12 }, 16);
        try g.ellipse(&g.centers, frame, .{ 0, -0.36 }, .{ 0.2, 0.22 }, 16);
        try g.ellipse(&g.flowers, frame, .{ 0, -0.05 }, splat(0.1), 12);
    }

    /// Round petals, and a big dark heart in a ring of stamens.
    fn anemone(g: *Garden, f: Layout.Flower) !void {
        const average = try g.petals(f, 8, 0.4, 1, &.{
            .{ 0, 0 },
            .{ 0.5, 0.2 },
            .{ 1.2, 0.5 },
            .{ 0.95, 0.85 },
            .{ 0.7, 1.05 },
            .{ -0.7, 1.05 },
            .{ -0.95, 0.85 },
            .{ -1.2, 0.5 },
            .{ -0.5, 0.2 },
            .{ 0, 0 },
        });
        for (0..14) |i| try g.dot(f.center + polar(float(i) / 14 * 2 * pi, average * 0.33), average * 0.04);
        try g.dot(f.center, average * 0.2);
    }

    /// Five petals that all lean the same way, as a pinwheel.
    fn plumeria(g: *Garden, f: Layout.Flower) !void {
        const start = g.random.float(f32) * 2 * pi;
        const average = try g.petalsFrom(f, start, 5, 0.42, 1, &.{
            .{ 0, 0 },
            .{ 0.6, 0.1 },
            .{ 1.6, 0.5 },
            .{ 1.1, 0.85 },
            .{ 0.8, 1.05 },
            .{ 0, 1.05 },
            .{ -0.3, 0.8 },
            .{ -0.7, 0.5 },
            .{ -0.3, 0.2 },
            .{ 0, 0 },
        });
        for (0..5) |i| {
            const d = polar(start + float(i) / 5 * 2 * pi, 1);
            const frame: Frame = .{ .origin = f.center, .x = d * splat(average), .y = turned(d) * splat(average) };
            try g.ellipse(&g.centers, frame, .{ 0.17, 0 }, .{ 0.17, 0.08 }, 14);
        }
    }

    /// Six pointed petals behind a trumpet with a frilled rim.
    fn daffodil(g: *Garden, f: Layout.Flower) !void {
        const average = try g.petals(f, 6, 0.4, 1, &.{
            .{ 0, 0 },
            .{ 0.8, 0.2 },
            .{ 1.3, 0.7 },
            .{ 0, 1.02 },
            .{ -1.3, 0.7 },
            .{ -0.8, 0.2 },
            .{ 0, 0 },
        });
        const rim = try g.arena.alloc(Point, 48);
        for (rim, 0..) |*p, i| {
            const a = float(i) / 48 * 2 * pi;
            p.* = f.center + polar(a, average * (0.38 + 0.035 * @sin(a * 9)));
        }
        try g.add(&g.centers, rim);
        try g.dot(f.center, average * 0.23);
        for (0..3) |i| try g.dot(f.center + polar(float(i) / 3 * 2 * pi, average * 0.08), average * 0.045);
    }

    /// Petals that stand up, and others that hang down in front and at the sides.
    fn iris(g: *Garden, f: Layout.Flower) !void {
        const frame = sideways(f, 0.8);
        for ([_]Frame{ frame, frame.mirrored() }) |half| try g.outline(&g.flowers, half, &.{
            .{ 0, 0.35 },
            .{ 0.3, 0.4 },
            .{ 0.85, 0.7 },
            .{ 0.5, 0.95 },
            .{ 0.2, 1 },
            .{ -0.1, 0.8 },
            .{ 0, 0.35 },
        });
        try g.outline(&g.flowers, frame, &.{
            .{ 0, 0.35 },
            .{ 0.45, 0.5 },
            .{ 0.4, 0.9 },
            .{ 0, 1.02 },
            .{ -0.4, 0.9 },
            .{ -0.45, 0.5 },
            .{ 0, 0.35 },
        });
        for ([_]Frame{ frame, frame.mirrored() }) |half| {
            try g.outline(&g.flowers, half, &.{
                .{ 0, 0.42 },
                .{ 0.4, 0.65 },
                .{ 1, 0.65 },
                .{ 1.05, 0.25 },
                .{ 1.05, -0.02 },
                .{ 0.6, 0 },
                .{ 0, 0.42 },
            });
            try g.ellipse(&g.centers, half, .{ 0.5, 0.42 }, .{ 0.16, 0.05 }, 12);
        }
        try g.outline(&g.flowers, frame, &.{
            .{ 0, 0.48 },
            .{ 0.35, 0.45 },
            .{ 0.55, 0 },
            .{ 0, -0.04 },
            .{ -0.55, 0 },
            .{ -0.35, 0.45 },
            .{ 0, 0.48 },
        });
        try g.ellipse(&g.centers, frame, .{ 0, 0.31 }, .{ 0.07, 0.11 }, 12);
    }

    /// Three spikes of small blossoms.
    fn lavender(g: *Garden, f: Layout.Flower) !void {
        const frame = sideways(f, 0.8);
        for ([_]f32{ -0.75, 0.75, 0 }) |lean| {
            const spike: Frame = .{
                .origin = frame.origin,
                .x = (frame.x * splat(@cos(lean)) - frame.y * splat(@sin(lean) * 0.6)) * splat(0.26),
                .y = (frame.x * splat(@sin(lean)) + frame.y * splat(@cos(lean))) * splat(if (lean == 0) 1 else 0.92),
            };
            try g.ellipse(&g.flowers, spike, .{ 0, 0.92 }, .{ 0.36, 0.11 }, 12);
            const rows = 4;
            for (0..rows) |k| {
                // From the top down.
                const y = 0.78 - float(k) * 0.17;
                const wide = 0.32 + 0.06 * float(@min(k, 3));
                for ([_]f32{ -1, 1 }) |side| try g.ellipse(&g.flowers, spike, .{ side * wide, y }, .{ wide * 1.1, 0.11 }, 12);
                if (k % 2 == 1) try g.ellipse(&g.centers, spike, .{ 0, y }, .{ 0.2, 0.06 }, 8);
            }
        }
    }

    /// A tuft of bristles out of a scaly cup.
    fn thistle(g: *Garden, f: Layout.Flower) !void {
        const frame = sideways(f, 0.7);
        const from: Point = .{ 0, 0.3 };
        for ([_]*Lines{ &g.flowers, &g.centers }, [_]usize{ 9, 4 }, [_]f32{ 0.72, 0.4 }) |lines, count, long| for (0..count) |i| {
            const lean = (float(i) / float(count - 1) - 0.5) * 2.1;
            const out: Point = .{ @sin(lean), @cos(lean) };
            const bristle: Frame = .{
                .origin = frame.at(from),
                .x = (frame.x * splat(out[1]) - frame.y * splat(out[0])) * splat(0.15),
                .y = (frame.x * splat(out[0] * 1.25) + frame.y * splat(out[1])) * splat(long),
            };
            try g.outline(lines, bristle, &.{ .{ -0.7, 0 }, .{ -1.2, 0.5 }, .{ -0.8, 0.8 }, .{ 0, 1 }, .{ 0.8, 0.8 }, .{ 1.2, 0.5 }, .{ 0.7, 0 } });
        };
        try g.ellipse(&g.buds, frame, .{ 0, 0.2 }, .{ 0.42, 0.25 }, 24);
        for ([_]Point{ .{ -0.2, 0.28 }, .{ 0.2, 0.28 }, .{ 0, 0.2 }, .{ -0.18, 0.1 }, .{ 0.18, 0.1 } }) |at| {
            try g.ellipse(&g.buds, frame, at, .{ 0.09, 0.07 }, 8);
        }
    }

    /// Gone to seed: a ball of little parachutes.
    fn dandelion(g: *Garden, f: Layout.Flower) !void {
        const average = averageRoom(f);
        for ([_]usize{ 13, 8 }, [_]f32{ 0.84, 0.48 }) |count, long| {
            const start = g.random.float(f32) * 2 * pi;
            for (0..count) |i| {
                const d = polar(start + float(i) / float(count) * 2 * pi, 1);
                const far = (room(f, d) + average) / 2 * long;
                try g.stamen(&g.flowers, f.center, f.center + d * splat(far), average * 0.13);
            }
        }
        try g.dot(f.center, average * 0.13);
    }

    /// Hangs from a thin tube: sepals bent back over a skirt, and long stamens.
    fn fuchsia(g: *Garden, f: Layout.Flower) !void {
        const frame = sideways(f, 0.7);
        const head = length(frame.y) * 0.035;
        for ([_]Point{ .{ -0.2, 0.98 }, .{ 0.2, 0.98 }, .{ 0, 1.05 } }) |at| {
            try g.stamen(&g.flowers, frame.at(.{ 0, 0.5 }), frame.at(at), head);
        }
        try g.outline(&g.centers, frame, &.{
            .{ 0, 0.32 },
            .{ 0.55, 0.35 },
            .{ 0.65, 0.6 },
            .{ 0.55, 0.78 },
            .{ 0.4, 0.86 },
            .{ 0.3, 0.72 },
            .{ 0.18, 0.78 },
            .{ 0.08, 0.86 },
            .{ -0.08, 0.86 },
            .{ -0.18, 0.78 },
            .{ -0.3, 0.72 },
            .{ -0.4, 0.86 },
            .{ -0.55, 0.78 },
            .{ -0.65, 0.6 },
            .{ -0.55, 0.35 },
            .{ 0, 0.32 },
        });
        // Over the skirt, so with it.
        for ([_]Frame{ frame, frame.mirrored() }) |half| try g.outline(&g.flowers, half, &.{
            .{ 0, 0.22 },
            .{ 0.4, 0.2 },
            .{ 0.8, 0.3 },
            .{ 1.05, 0.05 },
            .{ 1.05, 0.5 },
            .{ 0.6, 0.62 },
            .{ 0, 0.46 },
            .{ 0, 0.4 },
            .{ 0, 0.3 },
            .{ 0, 0.22 },
        });
        try g.ellipse(&g.flowers, frame, .{ 0, 0.16 }, .{ 0.14, 0.2 }, 16);
    }

    /// Three long petals hanging from a small green cup, with a mark on the middle one.
    fn snowdrop(g: *Garden, f: Layout.Flower) !void {
        const frame = sideways(f, 0.6);
        for ([_]Frame{ frame, frame.mirrored() }) |half| try g.outline(&g.flowers, half, &.{
            .{ 0, 0.1 },
            .{ 0.6, 0.15 },
            .{ 1.15, 0.7 },
            .{ 0.85, 0.95 },
            .{ 0.5, 1 },
            .{ 0.1, 0.6 },
            .{ 0, 0.1 },
        });
        try g.outline(&g.flowers, frame, &.{
            .{ 0, 0.1 },
            .{ 0.6, 0.4 },
            .{ 0.6, 0.95 },
            .{ 0, 1 },
            .{ -0.6, 0.95 },
            .{ -0.6, 0.4 },
            .{ 0, 0.1 },
        });
        for ([_]f32{ -1, 1 }) |side| try g.ellipse(&g.centers, frame, .{ side * 0.12, 0.82 }, .{ 0.1, 0.07 }, 12);
        try g.ellipse(&g.buds, frame, .{ 0, 0.1 }, .{ 0.2, 0.11 }, 16);
    }

    /// Petals of one shape all around the flower's center, starting anywhere.
    fn petals(g: *Garden, f: Layout.Flower, count: usize, wide: f32, long: f32, path: []const Point) !f32 {
        return g.petalsFrom(f, g.random.float(f32) * 2 * pi, count, wide, long, path);
    }

    /// `wide` is half a petal's width, as a part of how much room there is on average, which it
    /// returns. In `path`, x goes from -1 to 1 and y to 1.
    /// The even petals are under the odd ones.
    fn petalsFrom(g: *Garden, f: Layout.Flower, start: f32, count: usize, wide: f32, long: f32, path: []const Point) !f32 {
        const average = averageRoom(f);
        for ([_]usize{ 0, 1 }) |odd| {
            var i = odd;
            while (i < count) : (i += 2) {
                const d = polar(start + float(i) / float(count) * 2 * pi, 1);
                const tall = (room(f, d) + average) / 2 * 0.95 * long;
                try g.outline(&g.flowers, .{
                    .origin = f.center,
                    .x = turned(d) * splat(average * wide * long),
                    .y = d * splat(tall),
                }, path);
            }
        }
        return average;
    }

    fn dot(g: *Garden, center: Point, radius: f32) !void {
        try g.ellipse(&g.centers, .{ .origin = center, .x = .{ 1, 0 }, .y = .{ 0, 1 } }, .{ 0, 0 }, splat(radius), 16);
    }

    /// Two overlapping ovals.
    fn cappedBud(g: *Garden, bud: Layout.Bud) !void {
        const d = direction(bud.stem, bud.center);
        const frame: Frame = .{ .origin = bud.center, .x = d, .y = turned(d) };
        try g.ellipse(&g.buds, frame, .{ 1.8, 0 }, .{ 7.2, 6.3 }, 20);
        try g.ellipse(&g.buds, frame, .{ 3.6, -1.8 }, .{ 9, 6.3 }, 20);
    }

    /// Three petals out of a small cup.
    fn openBud(g: *Garden, bud: Layout.Bud) !void {
        const stem = bud.stem;
        const d = bud.center - stem;
        const top = stem + d * splat(0.3);
        const e = turned(d) * splat(0.45);
        const line = try g.arena.alloc(Point, 2 * steps);
        for (line[0..steps], line[steps..], 0..) |*left, *right, i| {
            const t = float(i) / steps;
            left.* = mix(mix(stem, top - e, t), mix(top - e, top, t), t);
            right.* = mix(mix(top, top + e, t), mix(top + e, stem, t), t);
        }
        try g.add(&g.buds, line);
        for ([_]f32{ -0.35, 0, 0.35 }) |turn| {
            const to = stem + polar(angle(d) + turn, length(d));
            try g.petal(stem, to, turned(direction(stem, to)) * splat(3));
        }
    }

    /// An oval between two sepals.
    fn wrappedBud(g: *Garden, bud: Layout.Bud) !void {
        const d = direction(bud.stem, bud.center);
        const frame: Frame = .{ .origin = bud.center, .x = d, .y = turned(d) };
        try g.ellipse(&g.flowers, frame, .{ 0, 0 }, .{ 8, 7 }, 20);
        const from = frame.at(.{ -15, 0 });
        for ([_]f32{ -10, 10 }) |side| {
            const to = frame.at(.{ 0, side });
            const width = turned(to - from) * splat(0.25);
            try g.add(&g.buds, try g.blade(from, mix(from, to, 0.3), mix(from, to, 0.7), to, width));
        }
    }

    /// Up one side from `from` to `to` and back down the other, so the point across from the n-th
    /// is the n-th from the end.
    fn blade(g: *Garden, from: Point, low: Point, high: Point, to: Point, side: Point) ![]Point {
        const line = try g.arena.alloc(Point, 2 * (steps + 1));
        const d = side * splat(0.65);
        for (0..steps + 1) |i| {
            const t = float(i) / steps;
            line[i] = bezier(.{ from, low - side, high - d, to }, t);
            line[line.len - 1 - i] = bezier(.{ from, low + side, high + d, to }, t);
        }
        return line;
    }

    /// The blade of `leaf`, reaching `long` of the way from its center to its tip.
    fn leafBlade(g: *Garden, leaf: Layout.Leaf, long: f32) ![]Point {
        const from = mix(leaf.a, leaf.b, 0.5);
        const least = length(leaf.tip - from) * 0.15;
        var side = (leaf.b - leaf.a) * splat(0.5);
        if (length(side) < least) {
            const along = if (length(side) > 0) side else turned(leaf.tip - from);
            side = direction(.{ 0, 0 }, along) * splat(least);
        }
        const to = mix(leaf.center, leaf.tip, long);
        return g.blade(from, mix(from, leaf.center, 0.5), leaf.center, to, side * splat(1.3));
    }

    /// Adds and returns the first `count` points of the line down the middle of `edge`. Leaves
    /// bigger than `branching` also get veins from it to either side.
    fn addVeins(g: *Garden, edge: []const Point, count: usize, branching: f32) ![]const Point {
        const middle = try g.arena.alloc(Point, count);
        for (middle, 0..) |*p, i| p.* = mix(edge[i], edge[edge.len - 1 - i], 0.4);
        const size = area(edge);
        if (size > branching) {
            var i: usize = 3;
            while (i + 3 < count) : (i += 3) {
                const t = float(i) / float(count) * 0.7 + 0.3;
                const j: usize = @trunc(float(edge.len) * 0.5 * t);
                const end = if (i % 2 == 0) edge[j] else edge[edge.len - 1 - j];
                try g.add(&g.veins, try g.arena.dupe(Point, &.{ middle[i], mix(middle[i], end, 0.7) }));
            }
        }
        if (size > 100) try g.add(&g.veins, middle);
        return middle;
    }

    fn smoothLeaf(g: *Garden, leaf: Layout.Leaf) !void {
        const edge = try g.leafBlade(leaf, 0.5);
        _ = try g.addVeins(edge, 18, 400);
        try g.add(&g.leaves, edge);
    }

    fn jaggedLeaf(g: *Garden, leaf: Layout.Leaf) !void {
        const edge = try g.leafBlade(leaf, 0.7);
        const middle = try g.addVeins(edge, 15, 200);
        const jagged = try g.arena.alloc(Point, edge.len);
        for (jagged, edge, 0..) |*p, q, i| {
            const along = @min(i, edge.len - 1 - i);
            const inner = middle[along * middle.len / (edge.len / 2)];
            p.* = mix(inner, q, @sin(float(i) * 8) * 0.2 + 1.2);
        }
        try g.add(&g.leaves, jagged);
    }

    /// Three lobes, one to each side and one ahead.
    fn lobedLeaf(g: *Garden, leaf: Layout.Leaf) !void {
        const from = mix(leaf.a, leaf.b, 0.5);
        const to = mix(leaf.center, leaf.tip, 0.7);
        const side = turned(direction(from, to));
        const left = lobe(leaf, side);
        const right = lobe(leaf, -side);
        const low = (from + from + leaf.center + left) / splat(4);
        const high = (from + from + leaf.center + right) / splat(4);
        const a = mix(leaf.a, from, 0.5);
        const b = mix(leaf.b, from, 0.5);

        var line: Line = .empty;
        try g.curve(&line, .{ from, a, bulge(a, left, 0.5), left });
        for ([_][2]Point{ .{ left, low }, .{ low, to }, .{ to, high }, .{ high, right } }) |part| {
            const p, const q = part;
            try g.curve(&line, .{ p, bulge(p, q, 0.3), bulge(p, q, 0.6), q });
        }
        try g.curve(&line, .{ right, bulge(right, b, 0.5), b, from });
        try g.add(&g.leaves, line.items);
    }
};

/// Coordinates of a flower's own.
const Frame = struct {
    origin: Point,
    x: Point,
    y: Point,

    fn at(frame: Frame, p: Point) Point {
        return frame.origin + frame.x * splat(p[0]) + frame.y * splat(p[1]);
    }

    fn mirrored(frame: Frame) Frame {
        return .{ .origin = frame.origin, .x = -frame.x, .y = frame.y };
    }
};

/// For a flower seen from the side: y is 0 near the stem and 1 near the far edge of the cell, x is
/// -1 to 1 from side to side, at most `widest` of the height each way.
fn sideways(f: Layout.Flower, widest: f32) Frame {
    const up = direction(f.stem, f.center);
    const origin = mix(f.stem, f.center, 0.4);
    const tall = 0.92 * (length(f.center - origin) + room(f, up));
    const wide = (room(f, turned(up)) + room(f, -turned(up))) * 0.5;
    const half = std.math.clamp(wide, tall * 0.35, tall * widest);
    return .{ .origin = origin, .x = turned(up) * splat(half), .y = up * splat(tall) };
}

/// From the flower's center to the edge of its cell.
fn room(f: Layout.Flower, d: Point) f32 {
    return length((ray(f.center, d, f.cell) orelse f.center) - f.center);
}

fn averageRoom(f: Layout.Flower) f32 {
    const rays = 12;
    var sum: f32 = 0;
    for (0..rays) |i| sum += room(f, polar(float(i) / rays * 2 * pi, 1));
    return sum / rays;
}

/// The farthest corner of its cell.
fn reach(f: Layout.Flower) f32 {
    var most: f32 = 0;
    for (f.cell) |p| most = @max(most, length(p - f.center));
    return most;
}

/// Where the leaf's side lobe ends, a little inside its cell.
fn lobe(leaf: Layout.Leaf, d: Point) Point {
    const l = if (ray(leaf.center, d, leaf.cell)) |end| length(end - leaf.center) else 1;
    return leaf.center + d * splat(l - @min(3, l * 0.5));
}

/// Where the ray from `from` leaves the polygon.
fn ray(from: Point, d: Point, polygon: []const Point) ?Point {
    var farthest: ?f32 = null;
    for (polygon, 0..) |a, i| {
        const edge = polygon[(i + 1) % polygon.len] - a;
        const across = cross(d, edge);
        if (@abs(across) < 1e-6) continue;
        const along = cross(a - from, edge) / across;
        const at = cross(a - from, d) / across;
        if (along >= 0 and at >= 0 and at <= 1) farthest = @max(farthest orelse 0, along);
    }
    return from + d * splat(farthest orelse return null);
}

fn bulge(a: Point, b: Point, t: f32) Point {
    return mix(a, b, t) + turned(b - a) * splat(0.15);
}

fn bezier(c: [4]Point, t: f32) Point {
    const u = 1 - t;
    return c[0] * splat(u * u * u) + c[1] * splat(3 * u * u * t) + c[2] * splat(3 * u * t * t) + c[3] * splat(t * t * t);
}

fn area(polygon: []const Point) f32 {
    var sum: f32 = 0;
    for (polygon, 0..) |p, i| sum += cross(p, polygon[(i + 1) % polygon.len]);
    return @abs(sum) / 2;
}

/// Of length 1. Up if they are the same point.
fn direction(from: Point, to: Point) Point {
    const l = length(to - from);
    return if (l > 1e-6) (to - from) / splat(l) else .{ 0, -1 };
}

fn turned(p: Point) Point {
    return .{ -p[1], p[0] };
}

fn polar(a: f32, r: f32) Point {
    return .{ @cos(a) * r, @sin(a) * r };
}

fn angle(p: Point) f32 {
    return std.math.atan2(p[1], p[0]);
}

fn length(p: Point) f32 {
    return @sqrt(@reduce(.Add, p * p));
}

fn cross(a: Point, b: Point) f32 {
    return a[0] * b[1] - a[1] * b[0];
}

fn mix(a: Point, b: Point, t: f32) Point {
    return a * splat(1 - t) + b * splat(t);
}

fn splat(v: f32) Point {
    return @splat(v);
}

fn float(n: usize) f32 {
    return @floatFromInt(n);
}

const nothing: Layout = .{ .vines = &.{}, .flowers = &.{}, .buds = &.{}, .leaves = &.{}, .gaps = &.{} };

fn expectFinite(shapes: types.Shapes) !void {
    for ([_][]const []const Point{ shapes.leaves, shapes.veins, shapes.flowers, shapes.centers, shapes.buds }) |lines| {
        for (lines) |line| {
            try std.testing.expect(line.len >= 2);
            for (line) |p| try std.testing.expect(std.math.isFinite(p[0]) and std.math.isFinite(p[1]));
        }
    }
}

test "flowers of every kind stay near their cell" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    var prng: std.Random.DefaultPrng = .init(0x5EED);

    const center: Point = .{ 100, 100 };
    var hexagon: [6]Point = undefined;
    var tiny: [6]Point = undefined;
    for (&hexagon, &tiny, 0..) |*p, *q, i| {
        p.* = center + polar(float(i) * pi / 3, 40);
        q.* = center + polar(float(i) * pi / 3, 0.2);
    }
    const thin: [4]Point = .{ .{ 60, 99 }, .{ 140, 99 }, .{ 140, 101 }, .{ 60, 101 } };

    for (std.enums.values(types.Kind)) |kind| for ([_][]const Point{ &hexagon, &tiny, &thin }) |cell| {
        for ([_]Point{ cell[0], mix(cell[0], cell[1], 0.5), center }) |stem| for (0..20) |_| {
            const flower: Layout.Flower = .{ .stem = stem, .center = center, .cell = cell };
            var layout = nothing;
            layout.flowers = &.{flower};
            const shapes = try make(arena_state.allocator(), prng.random(), layout, kind);
            // The thin one has no room for some petals.
            try std.testing.expect(shapes.flowers.len + shapes.centers.len > 0);
            try expectFinite(shapes);
            for ([_][]const []const Point{ shapes.flowers, shapes.centers, shapes.buds }) |lines| for (lines) |line| for (line) |p| {
                try std.testing.expect(length(p - center) <= 1.5 * reach(flower));
            };
        };
    };
}

test "empty layouts and coincident points" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var prng: std.Random.DefaultPrng = .init(0x5EED);

    const o: Point = .{ 0, 0 };
    const square: [4]Point = .{ .{ -20, -20 }, .{ 20, -20 }, .{ 20, 20 }, .{ -20, 20 } };
    const dot: [3]Point = @splat(o);
    for (std.enums.values(types.Kind)) |kind| {
        const shapes = try make(arena, prng.random(), .{
            .vines = &.{},
            .flowers = &.{ .{ .stem = o, .center = o, .cell = &.{} }, .{ .stem = o, .center = o, .cell = &dot } },
            .buds = &.{ .{ .stem = o, .center = o }, .{ .stem = .{ 0, 20 }, .center = o } },
            .leaves = &.{
                .{ .a = square[3], .b = square[2], .center = o, .tip = square[0], .cell = &square },
                .{ .a = square[0], .b = square[0], .center = o, .tip = square[2], .cell = &square },
                .{ .a = o, .b = o, .center = o, .tip = o, .cell = &dot },
                .{ .a = o, .b = o, .center = o, .tip = o, .cell = &.{} },
            },
            .gaps = &.{o},
        }, kind);
        try expectFinite(shapes);
        try std.testing.expectEqual(4, shapes.leaves.len);
        try std.testing.expect(shapes.flowers.len > 0);

        const empty = try make(arena, prng.random(), nothing, kind);
        try std.testing.expectEqual(0, empty.flowers.len + empty.buds.len + empty.leaves.len + empty.veins.len);
    }
}
