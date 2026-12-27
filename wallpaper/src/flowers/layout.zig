//! Grows the plant: vines walk along the borders of a Voronoi pattern, big cells become flowers and
//! the others fill with buds and leaves. Ported from the ornalt.dh sketch.

const std = @import("std");
const types = @import("types.zig");
const Allocator = std.mem.Allocator;
const List = std.ArrayList;
const Point = types.Point;
const Layout = types.Layout;

const sites_per_area = 200.0 / (512.0 * 512.0);
/// Big cells, where flowers grow, are the first of the sites.
const big_share = 0.2;
const big_weight = 2;
/// Points tried for each site; the one farthest from the others wins.
const tries = 16;
const relax_rounds = 3;
const steps_per_curve = 20;

pub fn grow(arena: Allocator, random: std.Random, width: f32, height: f32) !Layout {
    var plant = try Plant.init(arena, random, width, height);
    for (0..relax_rounds) |_| try plant.relax(width, height);
    for (plant.cells, plant.ids, plant.sites) |cell, ids, *site| {
        for (cell, ids) |*point, id| {
            if (id) |corner| point.* = plant.corners.items[corner];
        }
        // Relaxing can dent a cell; the middle of its hull is still inside.
        site.* = centroid(try convexHull(arena, cell));
    }
    try plant.walkAll();
    return plant.layout();
}

/// A stop on a vine.
const Stop = union(enum) { corner: u32, site: u32 };

const Plant = struct {
    arena: Allocator,
    sites: []Point,
    big: usize,
    cells: [][]Point,
    /// The corner each point of a cell is, null on the edge of the screen.
    ids: [][]?u32,
    corners: List(Point) = .empty,
    /// For each corner, the corners next to it and the sites around it.
    links: List(List(u32)) = .empty,
    around: List(List(u32)) = .empty,
    /// For each corner: 0 not yet on a vine, more than 1 where vines branch.
    visits: []u32 = &.{},
    /// Sites something grows in.
    taken: []bool,
    paths: List(List(Stop)) = .empty,

    fn init(arena: Allocator, random: std.Random, width: f32, height: f32) !Plant {
        const count: usize = @intFromFloat(@round(width * height * sites_per_area));
        const big: usize = @intFromFloat(@as(f32, @floatFromInt(count)) * big_share);
        const sites = try scatter(arena, random, count, big, width, height);
        var plant: Plant = .{
            .arena = arena,
            .sites = sites,
            .big = big,
            .cells = try arena.alloc([]Point, count),
            .ids = try arena.alloc([]?u32, count),
            .taken = try arena.alloc(bool, count),
        };
        @memset(plant.taken, false);

        // A corner is where the same three cells meet.
        var known: std.AutoHashMapUnmanaged([3]u32, u32) = .empty;
        const cells = try voronoi(arena, sites, width, height);
        for (cells, plant.cells, plant.ids, 0..) |sides, *cell, *ids, site| {
            cell.* = try arena.alloc(Point, sides.len);
            ids.* = try arena.alloc(?u32, sides.len);
            for (sides, cell.*, ids.*, 0..) |side, *point, *id, i| {
                point.* = side.from;
                id.* = null;
                const before = sides[(i + sides.len - 1) % sides.len].beyond;
                if (before == wall or side.beyond == wall) continue;
                var key: [3]u32 = .{ @intCast(site), before, side.beyond };
                std.mem.sort(u32, &key, {}, std.sort.asc(u32));
                const entry = try known.getOrPut(arena, key);
                if (!entry.found_existing) {
                    entry.value_ptr.* = @intCast(plant.corners.items.len);
                    try plant.corners.append(arena, side.from);
                    try plant.links.append(arena, .empty);
                    try plant.around.append(arena, .empty);
                }
                id.* = entry.value_ptr.*;
                try plant.around.items[id.*.?].append(arena, @intCast(site));
            }
            for (ids.*, 0..) |id, i| {
                try link(arena, plant.links.items, ids.*[(i + sides.len - 1) % sides.len], id);
            }
        }
        plant.visits = try arena.alloc(u32, plant.corners.items.len);
        @memset(plant.visits, 0);
        return plant;
    }

    /// Evens out the corners and pushes them away from the big sites.
    fn relax(plant: *Plant, width: f32, height: f32) !void {
        const cells = try voronoi(plant.arena, plant.corners.items, width, height);
        next: for (cells, plant.corners.items, plant.around.items) |sides, *corner, around| {
            if (sides.len < 3) continue;
            const points = try plant.arena.alloc(Point, sides.len);
            for (sides, points) |side, *point| {
                if (side.beyond == wall) continue :next;
                point.* = side.from;
            }
            var move = (centroid(points) - corner.*) * splat(0.5);
            for (around.items) |site| {
                if (site < plant.big) move += (corner.* - plant.sites[site]) * splat((big_weight - 1) * 0.1);
            }
            corner.* += move;
        }
    }

    /// Covers the corners with vines: from each big site first, then branching off the vines there
    /// are, then from any corner left.
    fn walkAll(plant: *Plant) !void {
        // Corners only ever become visited, so none of these has to look back.
        var site: u32 = 0;
        var corner: u32 = 0;
        var path: usize = 0;
        var stop: usize = 1;
        while (true) {
            while (path < plant.paths.items.len) {
                const stops = plant.paths.items[path].items;
                if (stop + 1 >= stops.len) {
                    path += 1;
                    stop = 1;
                } else if (plant.unvisited(plant.links.items[stops[stop].corner].items)) |next| {
                    plant.visits[stops[stop].corner] += 1;
                    try plant.walk(stops[stop], next);
                } else stop += 1;
            }
            while (site < plant.big) : (site += 1) {
                if (plant.taken[site]) continue;
                for (plant.ids[site]) |id| {
                    const first = id orelse continue;
                    if (plant.visits[first] != 0) continue;
                    plant.taken[site] = true;
                    try plant.walk(.{ .site = site }, first);
                    break;
                } else continue;
                break;
            } else {
                while (corner < plant.visits.len and plant.visits[corner] != 0) corner += 1;
                if (corner == plant.visits.len) return;
                try plant.walk(null, corner);
            }
        }
    }

    /// One vine, which goes on while it doesn't have to turn sharply or ends in a flower.
    fn walk(plant: *Plant, from: ?Stop, first: u32) !void {
        const arena = plant.arena;
        var path: List(Stop) = .empty;
        if (from) |stop| try path.append(arena, stop);
        var current = first;
        walking: while (true) {
            try path.append(arena, .{ .corner = current });
            plant.visits[current] = 1;
            for (plant.links.items[current].items) |next| {
                if (plant.visits[next] != 0) continue;
                if (path.items.len > 1) {
                    const p0 = plant.at(path.items[path.items.len - 2]);
                    const p1 = plant.corners.items[current];
                    const p2 = plant.corners.items[next];
                    const angle = turn(p0, p1, p2);
                    if (angle <= -std.math.pi / 4.0 or angle >= std.math.pi / 2.0) continue;
                    for (plant.around.items[next].items) |site| {
                        if (site >= plant.big or plant.taken[site]) continue;
                        if (@abs(turn(p1, p2, plant.sites[site])) >= std.math.pi / 2.0) continue;
                        plant.taken[site] = true;
                        plant.visits[next] = 1;
                        try path.append(arena, .{ .corner = next });
                        try path.append(arena, .{ .site = site });
                        break :walking;
                    }
                }
                current = next;
                continue :walking;
            }
            break;
        }
        if (path.items.len > 1) try plant.paths.append(arena, path);
    }

    fn layout(plant: *Plant) !Layout {
        const arena = plant.arena;
        var vines: List([]const Point) = .empty;
        var flowers: List(Layout.Flower) = .empty;
        var buds: List(Layout.Bud) = .empty;
        var leaves: List(Layout.Leaf) = .empty;
        var gaps: List(Point) = .empty;

        // Which corners a vine joins, as `links` is for the cells.
        const joined = try arena.alloc(List(u32), plant.corners.items.len);
        @memset(joined, .empty);
        for (plant.paths.items) |path| {
            for (path.items[0 .. path.items.len - 1], path.items[1..]) |a, b| {
                if (a == .corner and b == .corner) try link(arena, joined, a.corner, b.corner);
            }
        }

        for (plant.paths.items) |*path| {
            const end = path.items[path.items.len - 1];
            if (end == .corner) {
                for (plant.around.items[end.corner].items) |site| {
                    if (site >= plant.big or plant.taken[site]) continue;
                    plant.taken[site] = true;
                    try path.append(arena, .{ .site = site });
                    break;
                }
            }
            const stops = path.items;
            var points: List(Point) = .empty;
            for (stops) |stop| try points.append(arena, plant.at(stop));
            if (plant.planBud(stops[stops.len - 2], stops[stops.len - 1])) |site| {
                try buds.append(arena, .{ .stem = points.items[stops.len - 1], .center = plant.sites[site] });
                try points.append(arena, plant.sites[site]);
            }
            try vines.append(arena, try smoothen(arena, points.items));

            for (stops, 0..) |stop, i| {
                if (stop != .site) continue;
                try flowers.append(arena, .{
                    .stem = points.items[if (i == 0) 1 else i - 1],
                    .center = plant.sites[stop.site],
                    .cell = try convexHull(arena, plant.cells[stop.site]),
                });
            }
        }

        for (plant.taken, 0..) |taken, site| {
            if (taken) continue;
            if (plant.planLeaf(site, joined)) |leaf| {
                try leaves.append(arena, leaf);
            } else try gaps.append(arena, plant.sites[site]);
        }
        return .{
            .vines = vines.items,
            .flowers = flowers.items,
            .buds = buds.items,
            .leaves = leaves.items,
            .gaps = gaps.items,
        };
    }

    /// The largest free cell ahead of a vine's end.
    fn planBud(plant: *Plant, before: Stop, end: Stop) ?u32 {
        if (end != .corner or plant.visits[end.corner] > 1) return null;
        var best: ?u32 = null;
        var most: f32 = 0;
        for (plant.around.items[end.corner].items) |site| {
            if (plant.taken[site]) continue;
            const angle = turn(plant.at(before), plant.at(end), plant.sites[site]);
            const size = @abs(area(plant.cells[site]));
            if (size > most and @abs(angle) < std.math.pi / 2.0) {
                best = site;
                most = size;
            }
        }
        if (best) |site| plant.taken[site] = true;
        return best;
    }

    /// From a side a vine runs along to the point of the cell farthest from it.
    fn planLeaf(plant: *Plant, site: usize, joined: []const List(u32)) ?Layout.Leaf {
        const cell = plant.cells[site];
        const ids = plant.ids[site];
        var best: ?Layout.Leaf = null;
        var farthest: f32 = 0;
        for (ids, 0..) |id, i| {
            const j = (i + 1) % ids.len;
            const a = id orelse continue;
            const b = ids[j] orelse continue;
            if (std.mem.indexOfScalar(u32, joined[a].items, b) == null) continue;
            for (cell, 0..) |tip, k| {
                if (k == i or k == j) continue;
                const far = distanceToLine(tip, cell[i], cell[j]);
                if (far <= farthest) continue;
                farthest = far;
                best = .{ .a = cell[i], .b = cell[j], .center = plant.sites[site], .tip = tip, .cell = cell };
            }
        }
        return best;
    }

    fn unvisited(plant: *const Plant, corners: []const u32) ?u32 {
        for (corners) |corner| {
            if (plant.visits[corner] == 0) return corner;
        }
        return null;
    }

    fn at(plant: *const Plant, stop: Stop) Point {
        return switch (stop) {
            .corner => |corner| plant.corners.items[corner],
            .site => |site| plant.sites[site],
        };
    }
};

/// Joins two corners, unless either is on the edge of the screen.
fn link(arena: Allocator, links: []List(u32), a: ?u32, b: ?u32) !void {
    const pair = [2]u32{ a orelse return, b orelse return };
    for (pair, [2]u32{ pair[1], pair[0] }) |from, to| {
        if (std.mem.indexOfScalar(u32, links[from].items, to) == null) try links[from].append(arena, to);
    }
}

/// Random points kept apart, the first `big` of them twice as far.
fn scatter(arena: Allocator, random: std.Random, count: usize, big: usize, width: f32, height: f32) ![]Point {
    const points = try arena.alloc(Point, count);
    var grid = try Grid.init(arena, count, width, height);
    var found: List(u32) = .empty;
    for (points, 0..) |*point, i| {
        var best: f32 = 0;
        point.* = .{ 0, 0 };
        for (0..tries) |_| {
            const try_point: Point = .{ random.float(f32) * width, random.float(f32) * height };
            var nearest = std.math.inf(f32);
            var ring: usize = 0;
            while (try grid.ring(arena, &found, try_point, ring)) : (ring += 1) {
                for (found.items) |other| {
                    const weight: f32 = if (other < big) big_weight else 1;
                    nearest = @min(nearest, length(try_point - points[other]) / weight);
                }
                if (nearest <= grid.reach(ring) / big_weight) break;
            }
            if (nearest > best) {
                best = nearest;
                point.* = try_point;
            }
        }
        grid.add(point.*, @intCast(i));
    }
    return points;
}

/// A side of a Voronoi cell, up to where the next starts, and the point whose cell is beyond it.
const Side = struct { from: Point, beyond: u32 };
/// The edge of the screen.
const wall = std.math.maxInt(u32);

/// The part of the screen nearest to each point.
fn voronoi(arena: Allocator, points: []const Point, width: f32, height: f32) ![][]Side {
    var grid = try Grid.init(arena, points.len, width, height);
    for (points, 0..) |point, i| grid.add(point, @intCast(i));
    const cells = try arena.alloc([]Side, points.len);
    var found: List(u32) = .empty;
    var sides: List(Side) = .empty;
    var cut: List(Side) = .empty;
    for (points, cells, 0..) |point, *cell, i| {
        sides.clearRetainingCapacity();
        for ([4]Point{ .{ 0, 0 }, .{ width, 0 }, .{ width, height }, .{ 0, height } }) |corner| {
            try sides.append(arena, .{ .from = corner, .beyond = wall });
        }
        // How far away its corners are. Points over twice as far can't cut it.
        var radius = std.math.inf(f32);
        var ring: usize = 0;
        while (try grid.ring(arena, &found, point, ring)) : (ring += 1) {
            for (found.items) |other| {
                const normal = points[other] - point;
                if (other == i or dot(normal, normal) == 0 or length(normal) > 2 * radius) continue;
                const middle = (points[other] + point) * splat(0.5);
                cut.clearRetainingCapacity();
                for (sides.items, 0..) |side, k| {
                    const to = sides.items[(k + 1) % sides.items.len].from;
                    const a = dot(side.from - middle, normal);
                    const b = dot(to - middle, normal);
                    if (a <= 0) try cut.append(arena, side);
                    if ((a <= 0) != (b <= 0)) try cut.append(arena, .{
                        .from = side.from + (to - side.from) * splat(a / (a - b)),
                        .beyond = if (a <= 0) other else side.beyond,
                    });
                }
                std.mem.swap(List(Side), &sides, &cut);
            }
            radius = 0;
            for (sides.items) |side| radius = @max(radius, length(side.from - point));
            if (grid.reach(ring) >= 2 * radius) break;
        }
        cell.* = try arena.dupe(Side, sides.items);
    }
    return cells;
}

/// Finds the points near one, in squares that hold about one each.
const Grid = struct {
    size: f32,
    columns: usize,
    rows: usize,
    /// The last point added to each square, and the one added before each point.
    last: []u32,
    before: []u32,

    const none = std.math.maxInt(u32);

    fn init(arena: Allocator, count: usize, width: f32, height: f32) !Grid {
        const size = @sqrt(width * height / @as(f32, @floatFromInt(@max(1, count))));
        const columns = @as(usize, @intFromFloat(width / size)) + 1;
        const rows = @as(usize, @intFromFloat(height / size)) + 1;
        const grid: Grid = .{
            .size = size,
            .columns = columns,
            .rows = rows,
            .last = try arena.alloc(u32, columns * rows),
            .before = try arena.alloc(u32, count),
        };
        @memset(grid.last, none);
        return grid;
    }

    fn add(grid: *Grid, point: Point, index: u32) void {
        const x, const y = grid.square(point);
        const last = &grid.last[y * grid.columns + x];
        grid.before[index] = last.*;
        last.* = index;
    }

    /// Fills `found` with the points `away` squares from this one's. False when that's off the grid.
    fn ring(grid: Grid, arena: Allocator, found: *List(u32), point: Point, away: usize) !bool {
        found.clearRetainingCapacity();
        if (away >= @max(grid.columns, grid.rows)) return false;
        const x, const y = grid.square(point);
        for (y -| away..@min(y + away + 1, grid.rows)) |row| {
            const whole = row + away == y or row == y + away;
            var column = x -| away;
            while (column < @min(x + away + 1, grid.columns)) : (column += 1) {
                if (!whole and column + away != x and column != x + away) continue;
                var index = grid.last[row * grid.columns + column];
                while (index != none) : (index = grid.before[index]) try found.append(arena, index);
            }
        }
        return true;
    }

    /// Points in later rings are at least this far away.
    fn reach(grid: Grid, away: usize) f32 {
        return grid.size * @as(f32, @floatFromInt(away));
    }

    fn square(grid: Grid, point: Point) [2]usize {
        return .{
            @min(grid.columns - 1, @as(usize, @intFromFloat(@max(0, point[0] / grid.size)))),
            @min(grid.rows - 1, @as(usize, @intFromFloat(@max(0, point[1] / grid.size)))),
        };
    }
};

/// A smooth curve through the points, by John Hobby's method.
fn smoothen(arena: Allocator, all: []const Point) ![]const Point {
    // Its distances can't be zero.
    var points: List(Point) = .empty;
    for (all) |point| {
        if (points.items.len == 0 or length(point - points.items[points.items.len - 1]) > 0.001) {
            try points.append(arena, point);
        }
    }
    const p = points.items;
    const n = p.len - 1;
    if (n < 2) return p;

    // Everything here has one for each point: the angle the line turns there, and the angles the
    // curve leaves at, from a tridiagonal system solved forwards, then backwards.
    const gamma = try arena.alloc(f32, n + 1);
    const upper = try arena.alloc(f32, n + 1);
    const alpha = try arena.alloc(f32, n + 1);
    gamma[0] = 0;
    gamma[n] = 0;
    for (1..n) |i| gamma[i] = turn(p[i - 1], p[i], p[i + 1]);
    upper[0] = 1;
    alpha[0] = -gamma[1];
    for (1..n) |i| {
        const a = 1 / length(p[i] - p[i - 1]);
        const c = 1 / length(p[i + 1] - p[i]);
        const pivot = 2 * (a + c) - upper[i - 1] * a;
        upper[i] = c / pivot;
        alpha[i] = (-2 * gamma[i] * a - gamma[i + 1] * c - alpha[i - 1] * a) / pivot;
    }
    alpha[n] = -alpha[n - 1] / (1 - upper[n - 1]);
    var i = n;
    while (i > 0) {
        i -= 1;
        alpha[i] -= upper[i] * alpha[i + 1];
    }

    var curve: List(Point) = .empty;
    for (0..n) |k| {
        const chord = p[k + 1] - p[k];
        const beta = -gamma[k + 1] - alpha[k + 1];
        const c0 = p[k] + rotate(chord, alpha[k]) * splat(rho(alpha[k], beta) / 3);
        const c1 = p[k + 1] - rotate(chord, -beta) * splat(rho(beta, alpha[k]) / 3);
        for (0..steps_per_curve) |step| {
            const t = @as(f32, @floatFromInt(step)) / steps_per_curve;
            const s = 1 - t;
            try curve.append(arena, p[k] * splat(s * s * s) + c0 * splat(3 * s * s * t) +
                c1 * splat(3 * s * t * t) + p[k + 1] * splat(t * t * t));
        }
    }
    try curve.append(arena, p[n]);
    return curve.items;
}

/// How far the curve goes along its angle. Limited, as it has no end when both turn back.
fn rho(alpha: f32, beta: f32) f32 {
    return 2 / @max(0.5, 1 + (2 * @cos(beta) + @cos(alpha)) / 3);
}

fn splat(value: f32) Point {
    return @splat(value);
}

fn dot(a: Point, b: Point) f32 {
    return @reduce(.Add, a * b);
}

fn cross(a: Point, b: Point) f32 {
    return a[0] * b[1] - a[1] * b[0];
}

fn length(a: Point) f32 {
    return @sqrt(dot(a, a));
}

fn rotate(a: Point, angle: f32) Point {
    const sin = @sin(angle);
    const cos = @cos(angle);
    return .{ a[0] * cos - a[1] * sin, a[0] * sin + a[1] * cos };
}

/// The angle a line through these turns at the second.
fn turn(p0: Point, p1: Point, p2: Point) f32 {
    return std.math.atan2(cross(p1 - p0, p2 - p1), dot(p1 - p0, p2 - p1));
}

fn distanceToLine(point: Point, a: Point, b: Point) f32 {
    const along = length(b - a);
    return if (along == 0) 0 else @abs(cross(b - a, point - a)) / along;
}

// Both measure from the first point, as f32 is too coarse for products of screen coordinates.

fn area(points: []const Point) f32 {
    var sum: f32 = 0;
    for (points, 0..) |point, i| {
        sum += cross(point - points[0], points[(i + 1) % points.len] - points[0]);
    }
    return sum / 2;
}

fn centroid(points: []const Point) Point {
    var sum: Point = .{ 0, 0 };
    var middle: Point = .{ 0, 0 };
    for (points, 0..) |point, i| {
        const a = point - points[0];
        const b = points[(i + 1) % points.len] - points[0];
        sum += (a + b) * splat(cross(a, b));
        middle += a;
    }
    const size = area(points);
    // Next to no area: the average will do.
    if (@abs(size) < 0.001) return points[0] + middle / splat(@floatFromInt(points.len));
    return points[0] + sum / splat(6 * size);
}

fn convexHull(arena: Allocator, points: []const Point) ![]const Point {
    if (points.len < 3) return points;
    const sorted = try arena.dupe(Point, points);
    std.mem.sort(Point, sorted, {}, struct {
        fn before(_: void, a: Point, b: Point) bool {
            return if (a[0] == b[0]) a[1] < b[1] else a[0] < b[0];
        }
    }.before);
    var hull: List(Point) = .empty;
    // One side from left to right, then the other back.
    for (0..2) |_| {
        const start = hull.items.len;
        for (sorted) |point| {
            while (hull.items.len >= start + 2) {
                const a, const b = hull.items[hull.items.len - 2 ..][0..2].*;
                if (cross(b - a, point - b) > 0) break;
                _ = hull.pop();
            }
            try hull.append(arena, point);
        }
        _ = hull.pop();
        std.mem.reverse(Point, sorted);
    }
    return hull.items;
}

const testing = std.testing;

fn expectFinite(points: []const Point) !void {
    for (points) |point| try testing.expect(std.math.isFinite(point[0]) and std.math.isFinite(point[1]));
}

fn expectInside(point: Point, cell: []const Point) !void {
    try testing.expect(cell.len >= 3);
    for (cell, 0..) |a, i| {
        const b = cell[(i + 1) % cell.len];
        try testing.expect(cross(b - a, point - a) >= -0.01 * length(b - a));
    }
}

test "every seed and size" {
    const sizes = [_]Point{
        .{ 1, 1 },    .{ 7, 3 },      .{ 3840, 1 },  .{ 40, 40 },     .{ 60, 60 }, .{ 100, 100 },
        .{ 200, 90 }, .{ 100, 2000 }, .{ 512, 512 }, .{ 1920, 1080 },
    };
    for (sizes) |size| {
        const seeds: u64 = if (size[0] * size[1] > 1e5) 3 else 60;
        for (0..seeds) |seed| {
            var arena: std.heap.ArenaAllocator = .init(testing.allocator);
            defer arena.deinit();
            var random: std.Random.DefaultPrng = .init(seed);
            const plant = try grow(arena.allocator(), random.random(), size[0], size[1]);
            for (plant.vines) |vine| {
                try testing.expect(vine.len >= 2);
                try expectFinite(vine);
            }
            for (plant.flowers) |flower| {
                try expectFinite(&.{ flower.stem, flower.center });
                try expectFinite(flower.cell);
                try expectInside(flower.center, flower.cell);
            }
            for (plant.buds) |bud| try expectFinite(&.{ bud.stem, bud.center });
            for (plant.leaves) |leaf| {
                try expectFinite(&.{ leaf.a, leaf.b, leaf.center, leaf.tip });
                try expectFinite(leaf.cell);
            }
            try expectFinite(plant.gaps);

            const count: usize = @intFromFloat(@round(size[0] * size[1] * sites_per_area));
            const used = plant.flowers.len + plant.buds.len + plant.leaves.len + plant.gaps.len;
            try testing.expectEqual(count, used);
            if (size[0] == 512) {
                try testing.expect(plant.vines.len > 5);
                try testing.expect(plant.flowers.len > 5);
                try testing.expect(plant.buds.len > 5);
                try testing.expect(plant.leaves.len > 20);
            }
        }
    }
}

test "the same seed grows the same plant" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var plants: [2]Layout = undefined;
    for (&plants) |*plant| {
        var random: std.Random.DefaultPrng = .init(0x5eed);
        plant.* = try grow(arena.allocator(), random.random(), 512, 512);
    }
    try testing.expectEqualDeep(plants[0], plants[1]);
}

test "Voronoi cells cover the screen and hold what is nearest" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var prng: std.Random.DefaultPrng = .init(1);
    const random = prng.random();
    const points = try scatter(arena.allocator(), random, 200, 20, 512, 512);
    const cells = try voronoi(arena.allocator(), points, 512, 512);
    var total: f32 = 0;
    for (cells, points) |sides, point| {
        const cell = try arena.allocator().alloc(Point, sides.len);
        for (sides, cell) |side, *corner| corner.* = side.from;
        total += area(cell);
        try expectInside(point, cell);
        for (cell) |corner| {
            for (points) |other| try testing.expect(length(corner - point) <= length(corner - other) + 0.01);
        }
    }
    try testing.expectApproxEqRel(512 * 512, total, 0.0001);
}
