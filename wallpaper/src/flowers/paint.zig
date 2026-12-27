//! Antialiased software painter for the flowers preset.

const std = @import("std");
const Canvas = @import("../Canvas.zig");
const Point = @import("types.zig").Point;

/// Pixels of a line worked out at once.
const lanes = 8;
const Lanes = @Vector(lanes, f32);

/// Which parts of the canvas to paint.
pub const Tiles = struct {
    columns: usize,
    marks: []bool,

    const size = 32;

    pub fn init(arena: std.mem.Allocator, width: usize, height: usize) !Tiles {
        const columns = width / size + 1;
        const marks = try arena.alloc(bool, columns * (height / size + 1));
        @memset(marks, false);
        return .{ .columns = columns, .marks = marks };
    }

    /// Those that a rectangle in pixels touches.
    fn range(t: Tiles, low: Point, high: Point) [4]usize {
        const rows = t.marks.len / t.columns;
        return .{
            clamp(low[0] / size, t.columns),      clamp(low[1] / size, rows),
            clamp(high[0] / size + 1, t.columns), clamp(high[1] / size + 1, rows),
        };
    }

    pub fn mark(t: Tiles, low: Point, high: Point) void {
        const left, const top, const right, const bottom = t.range(low, high);
        for (top..bottom) |y| @memset(t.marks[y * t.columns ..][left..@max(left, right)], true);
    }

    fn touches(t: Tiles, low: Point, high: Point) bool {
        const left, const top, const right, const bottom = t.range(low, high);
        for (top..bottom) |y| {
            if (std.mem.findScalar(bool, t.marks[y * t.columns ..][left..@max(left, right)], true) != null) return true;
        }
        return false;
    }

    /// Around all of them, as left, top, right and bottom in pixels.
    pub fn bounds(t: Tiles, width: u32, height: u32) [4]u32 {
        var box: [4]u32 = .{ width, height, 0, 0 };
        for (t.marks, 0..) |marked, i| {
            if (!marked) continue;
            const x: u32 = @intCast(i % t.columns * size);
            const y: u32 = @intCast(i / t.columns * size);
            box = .{ @min(box[0], x), @min(box[1], y), @max(box[2], @min(x + size, width)), @max(box[3], @min(y + size, height)) };
        }
        return if (box[2] == 0 or box[3] == 0) @splat(0) else box;
    }
};

pub const Painter = struct {
    canvas: Canvas,
    /// Only these are painted, or everything.
    tiles: ?Tiles = null,
    /// Pixels per unit.
    scale: f32,
    arena: std.mem.Allocator,
    /// How much of each pixel around a shape it covers. All 0 between shapes.
    cover: std.ArrayList(f32) = .empty,

    pub fn background(p: *Painter, color: u32) void {
        const tiles = p.tiles orelse {
            for (0..p.canvas.height) |y| @memset(p.canvas.row(y), color);
            return;
        };
        for (0..p.canvas.height) |y| {
            const row = p.canvas.row(y);
            for (tiles.marks[y / Tiles.size * tiles.columns ..][0..tiles.columns], 0..) |marked, i| {
                if (marked) @memset(row[@min(i * Tiles.size, row.len)..@min((i + 1) * Tiles.size, row.len)], color);
            }
        }
    }

    /// Where the outline crosses itself, what is inside twice is outside.
    pub fn fill(p: *Painter, outline: []const Point, color: u32) !void {
        const box = try p.around(outline, 0) orelse return;
        // Each edge adds to a pixel how much more of it than of the pixel before lies right of the
        // edge, so that adding up a row from the left gives what is between the edges.
        for (outline, 0..) |point, i| {
            const a = box.place(p, point);
            const b = box.place(p, outline[(i + 1) % outline.len]);
            const top, const bottom, const sign: f32 = if (a[1] < b[1]) .{ a, b, 1 } else .{ b, a, -1 };
            if (top[1] == bottom[1]) continue;
            const slope = (bottom[0] - top[0]) / (bottom[1] - top[1]);
            var y: usize = @floor(@max(0, top[1]));
            while (y < box.height and float(y) < bottom[1]) : (y += 1) {
                const from = @max(float(y), top[1]);
                const to = @min(float(y + 1), bottom[1]);
                const x0 = @max(0, top[0] + (from - top[1]) * slope);
                const x1 = @max(0, top[0] + (to - top[1]) * slope);
                const right = @max(x0, x1);
                var left = @min(x0, x1);
                var rest = (to - from) * sign;
                const per_pixel = rest / (right - left);
                var x: usize = @floor(left);
                const row = box.row(p, y);
                while (true) : (x += 1) {
                    const end = @min(right, float(x + 1));
                    const part = if (end == right) rest else (end - left) * per_pixel;
                    const beyond = part * ((left + end) / 2 - float(x));
                    row[x] += part - beyond;
                    row[x + 1] += beyond;
                    if (end == right) break;
                    rest -= part;
                    left = end;
                }
            }
        }
        for (0..box.height) |y| {
            var sum: f32 = 0;
            for (box.row(p, y)) |*cover| {
                sum += cover.*;
                cover.* = @abs(sum - 2 * @round(sum / 2));
            }
        }
        box.blend(p, color);
    }

    /// With round ends and corners.
    pub fn stroke(p: *Painter, line: []const Point, closed: bool, width: f32, color: u32) !void {
        const reach = width * p.scale / 2 + 0.5;
        const box = try p.around(line, reach) orelse return;
        // Lines thinner than a pixel never cover all of one.
        const most = @min(1, reach * 2 - 1);
        for (line, 0..) |point, i| {
            if (i + 1 == line.len and !closed and i > 0) break;
            const a = box.place(p, point);
            const b = box.place(p, line[(i + 1) % line.len]);
            const along = b - a;
            const size = @reduce(.Add, along * along);
            const inverse = if (size > 0) 1 / size else 0;
            const low = @min(a, b) - splat(reach);
            const high = @max(a, b) + splat(reach + 1);
            for (clamp(low[1], box.height)..clamp(high[1], box.height)) |y| {
                const down = float(y) + 0.5 - a[1];
                const row = box.row(p, y);
                var x = clamp(low[0], box.width);
                while (float(x) < high[0]) : (x += lanes) {
                    const cover: *[lanes]f32 = row[x..][0..lanes];
                    const across = all(float(x) + 0.5 - a[0]) + std.simd.iota(f32, lanes);
                    const t = @min(all(1), @max(all(0), (across * all(along[0]) + all(down * along[1])) * all(inverse)));
                    const dx = across - all(along[0]) * t;
                    const dy = all(down) - all(along[1]) * t;
                    cover.* = @max(@as(Lanes, cover.*), @min(all(most), all(reach) - @sqrt(dx * dx + dy * dy)));
                }
            }
        }
        box.blend(p, color);
    }

    /// The pixels up to `margin` from the points, or null if none are on the canvas.
    fn around(p: *Painter, points: []const Point, margin: f32) !?Box {
        if (points.len == 0) return null;
        var low = points[0];
        var high = points[0];
        for (points) |point| {
            low = @min(low, point);
            high = @max(high, point);
        }
        low = @floor(low * splat(p.scale) - splat(margin));
        high = @ceil(high * splat(p.scale) + splat(margin));
        const size: Point = .{ float(p.canvas.width), float(p.canvas.height) };
        if (@reduce(.Or, high <= splat(0)) or @reduce(.Or, low >= size)) return null;
        if (p.tiles) |tiles| if (!tiles.touches(low, high)) return null;
        // Rows off the canvas are left out. Columns can't be: what they cover counts from the left.
        const top = @max(0, low[1]);
        const box: Box = .{
            .origin = .{ low[0], top },
            // Room for the last lanes of a row.
            .width = @trunc(high[0] - low[0] + 2 * lanes),
            .height = @trunc(@min(high[1], size[1]) - top),
        };
        const count = box.width * box.height;
        if (count > p.cover.items.len) try p.cover.appendNTimes(p.arena, 0, count - p.cover.items.len);
        return box;
    }
};

const Box = struct {
    origin: Point,
    width: usize,
    height: usize,

    fn row(box: Box, p: *Painter, y: usize) []f32 {
        return p.cover.items[y * box.width ..][0..box.width];
    }

    fn place(box: Box, p: *Painter, point: Point) Point {
        return point * splat(p.scale) - box.origin;
    }

    fn blend(box: Box, p: *Painter, color: u32) void {
        const skipped = clamp(-box.origin[0], box.width);
        const left = clamp(box.origin[0], p.canvas.width);
        const top: usize = @trunc(box.origin[1]);
        for (0..box.height) |y| {
            const covers = box.row(p, y);
            const pixels = p.canvas.row(top + y)[left..];
            const count = @min(pixels.len, box.width - skipped);
            const seen = covers[skipped..][0..count];
            if (p.tiles) |tiles| {
                const marks = tiles.marks[(top + y) / Tiles.size * tiles.columns ..][0..tiles.columns];
                var x: usize = 0;
                while (x < count) {
                    const tile = (left + x) / Tiles.size;
                    const end = @min(count, (tile + 1) * Tiles.size - left);
                    if (marks[tile]) for (pixels[x..end], seen[x..end]) |*pixel, cover| {
                        pixel.* = mix(pixel.*, color, cover);
                    };
                    x = end;
                }
            } else for (pixels[0..count], seen) |*pixel, cover| pixel.* = mix(pixel.*, color, cover);
            @memset(covers, 0);
        }
    }
};

fn mix(under: u32, over: u32, cover: f32) u32 {
    const part: u32 = @trunc(cover * 255 + 0.5);
    if (part == 0) return under;
    if (part == 255) return over;
    var mixed: u32 = 0;
    for ([_]u5{ 0, 8, 16 }) |shift| {
        const channel = (over >> shift & 0xff) * part + (under >> shift & 0xff) * (255 - part);
        mixed |= (channel + 127) / 255 << shift;
    }
    return mixed;
}

fn clamp(v: f32, most: usize) usize {
    return @trunc(std.math.clamp(v, 0, float(most)));
}

fn splat(v: f32) Point {
    return @splat(v);
}

fn all(v: f32) Lanes {
    return @splat(v);
}

fn float(n: usize) f32 {
    return @floatFromInt(n);
}

const testing = std.testing;

/// A black canvas with room around it that nothing may paint on.
const TestCanvas = struct {
    const size = 32;
    const stride = size + 3;
    const untouched = 0xdeadbeef;

    arena: std.heap.ArenaAllocator = .init(testing.allocator),
    pixels: [stride * (size + 1)]u32 = @splat(untouched),

    fn painter(t: *TestCanvas) Painter {
        var p: Painter = .{
            .canvas = .{ .pixels = t.pixels[0 .. stride * size], .width = size, .height = size, .stride = stride, .seconds = 0 },
            .scale = 1,
            .arena = t.arena.allocator(),
        };
        p.background(0);
        return p;
    }

    /// How many pixels are painted white, counting parts.
    fn painted(t: *TestCanvas) f32 {
        var sum: f32 = 0;
        for (0..size) |y| for (t.pixels[y * stride ..][0..size]) |pixel| {
            sum += float(pixel & 0xff) / 255;
        };
        return sum;
    }
};

test "shapes off the edges stay on the canvas" {
    var t: TestCanvas = .{};
    defer t.arena.deinit();
    var p = t.painter();
    var prng: std.Random.DefaultPrng = .init(0x5EED);
    const random = prng.random();
    for (0..500) |_| {
        var points: [8]Point = undefined;
        for (&points) |*point| point.* = .{ random.float(f32) * 96 - 32, random.float(f32) * 96 - 32 };
        const line = points[0..random.uintAtMost(usize, points.len)];
        try p.fill(line, random.int(u24));
        try p.stroke(line, random.boolean(), random.float(f32) * 6, random.int(u24));
    }
    for (t.pixels, 0..) |pixel, i| {
        const inside = i % TestCanvas.stride < TestCanvas.size and i / TestCanvas.stride < TestCanvas.size;
        try testing.expect(if (inside) pixel <= 0xffffff else pixel == TestCanvas.untouched);
    }
    for (p.cover.items) |cover| try testing.expectEqual(0, cover);
}

test "a fill covers its exact area" {
    var t: TestCanvas = .{};
    defer t.arena.deinit();
    var p = t.painter();
    // Half off the left and the top.
    try p.fill(&.{ .{ -9, -9 }, .{ 2.5, -9 }, .{ 2.5, 1.5 }, .{ -9, 1.5 } }, 0xffffff);
    for ([_][4]u32{ .{ 0xffffff, 0xffffff, 0x808080, 0 }, .{ 0x808080, 0x808080, 0x404040, 0 } }, 0..) |row, y| {
        try testing.expectEqualSlices(u32, &row, p.canvas.row(y)[0..4]);
    }

    var prng: std.Random.DefaultPrng = .init(0x5EED);
    const random = prng.random();
    for (0..200) |_| {
        var points: [3]Point = undefined;
        for (&points) |*point| point.* = .{ random.float(f32) * 32, random.float(f32) * 32 };
        const a = points[1] - points[0];
        const b = points[2] - points[0];
        p.background(0);
        try p.fill(&points, 0xffffff);
        try testing.expectApproxEqAbs(@abs(a[0] * b[1] - a[1] * b[0]) / 2, t.painted(), 0.1);
    }

    // What is inside twice is outside.
    p.background(0);
    try p.fill(&.{ .{ 0, 0 }, .{ 20, 0 }, .{ 20, 20 }, .{ 10, 20 }, .{ 10, 10 }, .{ 30, 10 }, .{ 30, 30 }, .{ 0, 30 } }, 0xffffff);
    try testing.expectEqual(0, p.canvas.row(15)[15]);
    try testing.expectEqual(0xffffff, p.canvas.row(5)[5]);
}

test "a stroke has its width, once where it overlaps" {
    var t: TestCanvas = .{};
    defer t.arena.deinit();
    var p = t.painter();
    for ([_]f32{ 0.5, 1, 2, 5 }) |width| {
        p.background(0);
        try p.stroke(&.{ .{ 4, 16 }, .{ 28, 16 }, .{ 4, 16 } }, true, width, 0xffffff);
        var sum: f32 = 0;
        for (0..TestCanvas.size) |y| sum += float(p.canvas.row(y)[15] & 0xff) / 255;
        try testing.expectApproxEqAbs(width, sum, 0.01);
    }
}
