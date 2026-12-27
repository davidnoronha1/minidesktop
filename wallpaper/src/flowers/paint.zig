//! Antialiased software painter for the flower preset.

const std = @import("std");
const Canvas = @import("../Canvas.zig");
const types = @import("types.zig");

const Vec2 = struct { x: f64, y: f64 };

const Edge = struct {
    x0: f64,
    y0: f64,
    x1: f64,
    y1: f64,
    m: f64,
};

const Seg = struct {
    x0: f64,
    y0: f64,
    x1: f64,
    y1: f64,
    sign: f64,
};

const StrokeSeg = struct {
    ax: f64,
    ay: f64,
    dx: f64,
    dy: f64,
    len2: f64,
    miny: f64,
    maxy: f64,
};

const Scratch = struct {
    a: std.ArrayList(Vec2) = .empty,
    b: std.ArrayList(Vec2) = .empty,
    edges: std.ArrayList(Edge) = .empty,
    levels: std.ArrayList(f64) = .empty,
    active: std.ArrayList(u32) = .empty,
    cuts: std.ArrayList(f64) = .empty,
    segs: std.ArrayList(Seg) = .empty,
    active_segs: std.ArrayList(u32) = .empty,
    rows: std.ArrayList(f64) = .empty,
    delta: std.ArrayList(f64) = .empty,
    stroke_segs: std.ArrayList(StrokeSeg) = .empty,
};

pub const Painter = struct {
    canvas: Canvas,
    scale: f32,
    arena: std.mem.Allocator,
    scratch: Scratch = .{},

    pub fn background(p: *Painter, color: u32) void {
        const c = color & 0xffffff;
        const h: usize = @intCast(p.canvas.height);
        var y: usize = 0;
        while (y < h) : (y += 1) @memset(p.canvas.row(y), c);
    }

    pub fn fill(p: *Painter, outline: []const types.Point, color: u32) !void {
        if (outline.len < 3) return;
        const scale = @as(f64, p.scale);
        if (!(scale > 0) or !std.math.isFinite(scale)) return;
        const w: usize = @intCast(p.canvas.width);
        const h: usize = @intCast(p.canvas.height);
        if (w == 0 or h == 0) return;
        const wf: f64 = @floatFromInt(w);
        const hf: f64 = @floatFromInt(h);

        var a = &p.scratch.a;
        a.clearRetainingCapacity();
        try a.ensureTotalCapacity(p.arena, outline.len);
        var minx: f64 = std.math.inf(f64);
        var maxx: f64 = -std.math.inf(f64);
        var miny: f64 = std.math.inf(f64);
        var maxy: f64 = -std.math.inf(f64);
        for (outline) |pt| {
            const x = @as(f64, pt[0]) * scale;
            const y = @as(f64, pt[1]) * scale;
            if (!std.math.isFinite(x) or !std.math.isFinite(y)) return;
            a.appendAssumeCapacity(.{ .x = x, .y = y });
            if (x < minx) minx = x;
            if (x > maxx) maxx = x;
            if (y < miny) miny = y;
            if (y > maxy) maxy = y;
        }
        if (maxx <= 0 or minx >= wf or maxy <= 0 or miny >= hf) return;

        var poly: []const Vec2 = a.items;
        if (minx < 0 or maxx > wf or miny < 0 or maxy > hf) {
            poly = try clipRect(p, wf, hf);
            if (poly.len < 3) return;
            minx = std.math.inf(f64);
            maxx = -std.math.inf(f64);
            miny = std.math.inf(f64);
            maxy = -std.math.inf(f64);
            for (poly) |v| {
                if (v.x < minx) minx = v.x;
                if (v.x > maxx) maxx = v.x;
                if (v.y < miny) miny = v.y;
                if (v.y > maxy) maxy = v.y;
            }
        }
        if (maxx <= 0 or minx >= wf or maxy <= 0 or miny >= hf) return;

        const col0 = toIndexFloor(minx, 0, w);
        const col1 = toIndexCeil(maxx, 0, w);
        const row0 = toIndexFloor(miny, 0, h);
        const row1 = toIndexCeil(maxy, 0, h);
        if (col0 >= col1 or row0 >= row1) return;

        var edges = &p.scratch.edges;
        edges.clearRetainingCapacity();
        var levels = &p.scratch.levels;
        levels.clearRetainingCapacity();
        try levels.ensureTotalCapacity(p.arena, poly.len);
        const n = poly.len;
        for (poly, 0..) |v, i| {
            levels.appendAssumeCapacity(v.y);
            const q = poly[(i + 1) % n];
            if (v.y == q.y) continue;
            if (v.y < q.y) {
                try edges.append(p.arena, .{
                    .x0 = v.x,
                    .y0 = v.y,
                    .x1 = q.x,
                    .y1 = q.y,
                    .m = (q.x - v.x) / (q.y - v.y),
                });
            } else {
                try edges.append(p.arena, .{
                    .x0 = q.x,
                    .y0 = q.y,
                    .x1 = v.x,
                    .y1 = v.y,
                    .m = (v.x - q.x) / (v.y - q.y),
                });
            }
        }
        if (edges.items.len == 0) return;
        std.mem.sort(f64, levels.items, {}, lessF64);
        var lc: usize = 0;
        for (levels.items) |y| {
            if (lc == 0 or y != levels.items[lc - 1]) {
                levels.items[lc] = y;
                lc += 1;
            }
        }
        levels.shrinkRetainingCapacity(lc);
        if (lc < 2) return;
        std.mem.sort(Edge, edges.items, {}, lessEdge);

        const segs = &p.scratch.segs;
        segs.clearRetainingCapacity();
        const active = &p.scratch.active;
        active.clearRetainingCapacity();
        var cursor: usize = 0;
        var li: usize = 0;
        while (li + 1 < levels.items.len) : (li += 1) {
            const ya = levels.items[li];
            const yb = levels.items[li + 1];
            if (!(yb > ya)) continue;
            while (cursor < edges.items.len and edges.items[cursor].y0 <= ya) : (cursor += 1) {
                try active.append(p.arena, @intCast(cursor));
            }
            var k: usize = 0;
            for (active.items) |ei| {
                if (edges.items[ei].y1 > ya) {
                    active.items[k] = ei;
                    k += 1;
                }
            }
            active.shrinkRetainingCapacity(k);
            if (active.items.len < 2) continue;
            try emitSlab(p, edges.items, active.items, ya, yb, segs);
        }
        if (segs.items.len == 0) return;

        var rows = &p.scratch.rows;
        try rows.resize(p.arena, w);
        var delta = &p.scratch.delta;
        try delta.resize(p.arena, w + 1);
        const active_segs = &p.scratch.active_segs;
        active_segs.clearRetainingCapacity();
        const c = color & 0xffffff;

        var seg_cursor: usize = 0;
        var y = row0;
        while (y < row1) : (y += 1) {
            const rs: f64 = @floatFromInt(y);
            const re = rs + 1.0;
            while (seg_cursor < segs.items.len and segs.items[seg_cursor].y0 < re) : (seg_cursor += 1) {
                try active_segs.append(p.arena, @intCast(seg_cursor));
            }
            var k: usize = 0;
            for (active_segs.items) |si| {
                if (segs.items[si].y1 > rs) {
                    active_segs.items[k] = si;
                    k += 1;
                }
            }
            active_segs.shrinkRetainingCapacity(k);
            @memset(rows.items[col0..col1], 0);
            @memset(delta.items[col0..col1], 0);

            for (active_segs.items) |si| {
                const s = &segs.items[si];
                const t0 = @max(s.y0, rs);
                const t1 = @min(s.y1, re);
                if (!(t1 > t0)) continue;
                const inv = 1.0 / (s.y1 - s.y0);
                const xa = s.x0 + (s.x1 - s.x0) * ((t0 - s.y0) * inv);
                const xb = s.x0 + (s.x1 - s.x0) * ((t1 - s.y0) * inv);
                const dt = t1 - t0;
                const min_x = @min(xa, xb);
                const max_x = @max(xa, xb);

                const full_idx = toIndexClamped(@ceil(max_x), col0, col1);
                if (full_idx < col1) delta.items[full_idx] += s.sign * dt;

                const p0 = toIndexClamped(@floor(min_x), col0, col1);
                const p1 = toIndexClamped(@ceil(max_x), col0, col1);
                var x_idx = p0;
                while (x_idx < p1) : (x_idx += 1) {
                    const xf: f64 = @floatFromInt(x_idx);
                    rows.items[x_idx] += s.sign * dt * clampIntegral(xf + 1.0 - xa, xf + 1.0 - xb);
                }
            }

            var full: f64 = 0;
            const row = p.canvas.row(y);
            var x_idx = col0;
            while (x_idx < col1) : (x_idx += 1) {
                full += delta.items[x_idx];
                blendPixel(&row[x_idx], c, full + rows.items[x_idx]);
            }
        }
    }

    pub fn stroke(p: *Painter, line: []const types.Point, closed: bool, width: f32, color: u32) !void {
        if (line.len == 0) return;
        const scale = @as(f64, p.scale);
        if (!(scale > 0) or !std.math.isFinite(scale)) return;
        if (!(width > 0) or !std.math.isFinite(width)) return;
        const w: usize = @intCast(p.canvas.width);
        const h: usize = @intCast(p.canvas.height);
        if (w == 0 or h == 0) return;
        const wf: f64 = @floatFromInt(w);
        const hf: f64 = @floatFromInt(h);
        const radius = @as(f64, width) * scale * 0.5;
        if (!(radius > 0) or !std.math.isFinite(radius)) return;
        const rmax = radius + 0.5;
        const cap = @min(1.0, 2.0 * radius);

        const pts = &p.scratch.a;
        pts.clearRetainingCapacity();
        try pts.ensureTotalCapacity(p.arena, line.len);
        var minx: f64 = std.math.inf(f64);
        var maxx: f64 = -std.math.inf(f64);
        var miny: f64 = std.math.inf(f64);
        var maxy: f64 = -std.math.inf(f64);
        for (line) |pt| {
            const x = @as(f64, pt[0]) * scale;
            const y = @as(f64, pt[1]) * scale;
            if (!std.math.isFinite(x) or !std.math.isFinite(y)) return;
            pts.appendAssumeCapacity(.{ .x = x, .y = y });
            if (x < minx) minx = x;
            if (x > maxx) maxx = x;
            if (y < miny) miny = y;
            if (y > maxy) maxy = y;
        }
        if (maxx + rmax < 0 or minx - rmax > wf or maxy + rmax < 0 or miny - rmax > hf) return;

        const segs = &p.scratch.stroke_segs;
        segs.clearRetainingCapacity();
        const n = pts.items.len;
        if (n == 1) {
            const q = pts.items[0];
            try segs.append(p.arena, .{ .ax = q.x, .ay = q.y, .dx = 0, .dy = 0, .len2 = 0, .miny = q.y, .maxy = q.y });
        } else {
            var i: usize = 0;
            while (i + 1 < n) : (i += 1) try appendStrokeSeg(p, pts.items[i], pts.items[i + 1], segs);
            if (closed) try appendStrokeSeg(p, pts.items[n - 1], pts.items[0], segs);
        }
        if (segs.items.len == 0) return;

        const col0 = toIndexFloor(minx - rmax - 1.0, 0, w);
        const col1 = toIndexCeil(maxx + rmax + 1.0, 0, w);
        const row0 = toIndexFloor(miny - rmax - 1.0, 0, h);
        const row1 = toIndexCeil(maxy + rmax + 1.0, 0, h);
        if (col0 >= col1 or row0 >= row1) return;

        var rows = &p.scratch.rows;
        try rows.resize(p.arena, w);
        const c = color & 0xffffff;

        var y = row0;
        while (y < row1) : (y += 1) {
            const yc: f64 = @as(f64, @floatFromInt(y)) + 0.5;
            @memset(rows.items[col0..col1], 0);
            for (segs.items) |s| {
                if (yc < s.miny - rmax or yc > s.maxy + rmax) continue;
                var xlo: f64 = undefined;
                var xhi: f64 = undefined;
                if (@abs(s.dy) <= 1e-12) {
                    const bx = s.ax + s.dx;
                    xlo = @min(s.ax, bx) - rmax;
                    xhi = @max(s.ax, bx) + rmax;
                } else {
                    var t0 = ((yc - rmax) - s.ay) / s.dy;
                    var t1 = ((yc + rmax) - s.ay) / s.dy;
                    if (t0 > t1) std.mem.swap(f64, &t0, &t1);
                    t0 = @max(0.0, t0);
                    t1 = @min(1.0, t1);
                    if (!(t1 >= t0)) continue;
                    const x0 = s.ax + s.dx * t0;
                    const x1 = s.ax + s.dx * t1;
                    xlo = @min(x0, x1) - rmax;
                    xhi = @max(x0, x1) + rmax;
                }
                const lo = toIndexClamped(@floor(xlo - 0.5), col0, col1);
                const hi = toIndexClamped(@ceil(xhi + 0.5), col0, col1);
                var x = lo;
                while (x < hi) : (x += 1) {
                    const xc: f64 = @as(f64, @floatFromInt(x)) + 0.5;
                    const wx = xc - s.ax;
                    const wy = yc - s.ay;
                    var d2: f64 = undefined;
                    if (s.len2 > 0) {
                        var t = (wx * s.dx + wy * s.dy) / s.len2;
                        if (t < 0) t = 0 else if (t > 1) t = 1;
                        const ex = xc - (s.ax + s.dx * t);
                        const ey = yc - (s.ay + s.dy * t);
                        d2 = ex * ex + ey * ey;
                    } else {
                        d2 = wx * wx + wy * wy;
                    }
                    if (d2 < rmax * rmax) {
                        const cov = @min(cap, rmax - @sqrt(d2));
                        if (cov > rows.items[x]) rows.items[x] = cov;
                    }
                }
            }
            const row = p.canvas.row(y);
            var x = col0;
            while (x < col1) : (x += 1) {
                const cov = rows.items[x];
                if (cov > 0) blendPixel(&row[x], c, cov);
            }
        }
    }
};

fn appendStrokeSeg(p: *Painter, a: Vec2, b: Vec2, segs: *std.ArrayList(StrokeSeg)) !void {
    const dx = b.x - a.x;
    const dy = b.y - a.y;
    try segs.append(p.arena, .{
        .ax = a.x,
        .ay = a.y,
        .dx = dx,
        .dy = dy,
        .len2 = dx * dx + dy * dy,
        .miny = @min(a.y, b.y),
        .maxy = @max(a.y, b.y),
    });
}

fn clipRect(p: *Painter, w: f64, h: f64) ![]const Vec2 {
    var src: []const Vec2 = p.scratch.a.items;
    const dsts = [2]*std.ArrayList(Vec2){ &p.scratch.b, &p.scratch.a };
    const specs = [4]struct { axis: u1, bound: f64, ge: bool }{
        .{ .axis = 0, .bound = 0, .ge = true },
        .{ .axis = 0, .bound = w, .ge = false },
        .{ .axis = 1, .bound = 0, .ge = true },
        .{ .axis = 1, .bound = h, .ge = false },
    };
    for (specs, 0..) |spec, i| {
        try clipHalf(p.arena, src, dsts[i % 2], spec.axis, spec.bound, spec.ge);
        src = dsts[i % 2].items;
        if (src.len == 0) return src;
    }
    return src;
}

fn clipHalf(arena: std.mem.Allocator, src: []const Vec2, dst: *std.ArrayList(Vec2), axis: u1, bound: f64, ge: bool) !void {
    dst.clearRetainingCapacity();
    if (src.len == 0) return;
    var prev = src[src.len - 1];
    var pv = if (axis == 0) prev.x else prev.y;
    var prev_in = if (ge) pv >= bound else pv <= bound;
    for (src) |cur| {
        const cv = if (axis == 0) cur.x else cur.y;
        const cur_in = if (ge) cv >= bound else cv <= bound;
        if (cur_in != prev_in) {
            const denom = cv - pv;
            if (denom != 0) {
                var t = (bound - pv) / denom;
                if (t < 0) t = 0 else if (t > 1) t = 1;
                var q = Vec2{
                    .x = prev.x + (cur.x - prev.x) * t,
                    .y = prev.y + (cur.y - prev.y) * t,
                };
                if (axis == 0) q.x = bound else q.y = bound;
                try dst.append(arena, q);
            }
        }
        if (cur_in) try dst.append(arena, cur);
        prev = cur;
        pv = cv;
        prev_in = cur_in;
    }
}

fn emitSlab(p: *Painter, edges: []const Edge, active: []u32, ya: f64, yb: f64, segs: *std.ArrayList(Seg)) !void {
    const cuts = &p.scratch.cuts;
    cuts.clearRetainingCapacity();
    for (0..active.len) |i| {
        const e1 = &edges[active[i]];
        const a0 = evalEdge(e1, ya);
        const a1 = evalEdge(e1, yb);
        for (i + 1..active.len) |j| {
            const e2 = &edges[active[j]];
            const d0 = a0 - evalEdge(e2, ya);
            const d1 = a1 - evalEdge(e2, yb);
            if ((d0 > 0 and d1 < 0) or (d0 < 0 and d1 > 0)) {
                const t = d0 / (d0 - d1);
                const yc = ya + (yb - ya) * t;
                if (yc > ya and yc < yb) try cuts.append(p.arena, yc);
            }
        }
    }
    if (cuts.items.len == 0) {
        try emitPairs(p, edges, active, ya, yb, segs);
        return;
    }
    std.mem.sort(f64, cuts.items, {}, lessF64);
    var prev = ya;
    for (cuts.items) |cut| {
        if (!(cut > prev)) continue;
        try emitPairs(p, edges, active, prev, cut, segs);
        prev = cut;
    }
    if (yb > prev) try emitPairs(p, edges, active, prev, yb, segs);
}

fn emitPairs(p: *Painter, edges: []const Edge, active: []u32, ya: f64, yb: f64, segs: *std.ArrayList(Seg)) !void {
    const mid = ya + (yb - ya) * 0.5;
    const ctx = SortCtx{ .edges = edges, .mid = mid };
    std.mem.sort(u32, active, ctx, lessActive);
    var i: usize = 0;
    while (i + 1 < active.len) : (i += 2) {
        const el = &edges[active[i]];
        const er = &edges[active[i + 1]];
        try segs.append(p.arena, .{ .x0 = evalEdge(el, ya), .y0 = ya, .x1 = evalEdge(el, yb), .y1 = yb, .sign = 1.0 });
        try segs.append(p.arena, .{ .x0 = evalEdge(er, ya), .y0 = ya, .x1 = evalEdge(er, yb), .y1 = yb, .sign = -1.0 });
    }
}

const SortCtx = struct { edges: []const Edge, mid: f64 };

inline fn evalEdge(e: *const Edge, y: f64) f64 {
    return e.x0 + e.m * (y - e.y0);
}

fn lessActive(ctx: SortCtx, a: u32, b: u32) bool {
    const xa = evalEdge(&ctx.edges[a], ctx.mid);
    const xb = evalEdge(&ctx.edges[b], ctx.mid);
    if (xa < xb) return true;
    if (xa > xb) return false;
    return a < b;
}

fn lessF64(_: void, a: f64, b: f64) bool {
    return a < b;
}

fn lessEdge(_: void, a: Edge, b: Edge) bool {
    return a.y0 < b.y0;
}

inline fn F(u: f64) f64 {
    if (u <= 0) return 0;
    if (u >= 1) return u - 0.5;
    return 0.5 * u * u;
}

inline fn clampIntegral(ua: f64, ub: f64) f64 {
    const du = ub - ua;
    if (@abs(du) < 1e-12) {
        const u = 0.5 * (ua + ub);
        if (u <= 0) return 0;
        if (u >= 1) return 1;
        return u;
    }
    var v = (F(ub) - F(ua)) / du;
    if (v < 0) v = 0 else if (v > 1) v = 1;
    return v;
}

fn toIndexFloor(v: f64, lo: usize, hi: usize) usize {
    return toIndexClamped(@floor(v), lo, hi);
}

fn toIndexCeil(v: f64, lo: usize, hi: usize) usize {
    return toIndexClamped(@ceil(v), lo, hi);
}

inline fn toIndexClamped(v: f64, lo: usize, hi: usize) usize {
    if (!(v > @as(f64, @floatFromInt(lo)))) return lo;
    if (v >= @as(f64, @floatFromInt(hi))) return hi;
    return @intFromFloat(v);
}

inline fn blendPixel(pixel: *u32, color: u32, coverage: f64) void {
    if (!(coverage > 0)) return;
    if (coverage >= 1.0) {
        pixel.* = color;
        return;
    }
    const a: u32 = @intFromFloat(coverage * 255.0 + 0.5);
    if (a == 0) return;
    if (a >= 255) {
        pixel.* = color;
        return;
    }
    const inv: u32 = 255 - a;
    const dst = pixel.*;
    const r = (((color >> 16) & 0xff) * a + ((dst >> 16) & 0xff) * inv + 127) / 255;
    const g = (((color >> 8) & 0xff) * a + ((dst >> 8) & 0xff) * inv + 127) / 255;
    const b = ((color & 0xff) * a + (dst & 0xff) * inv + 127) / 255;
    pixel.* = (r << 16) | (g << 8) | b;
}

const testing = std.testing;
const guard_color = 0xdeadbeef;

const TestCanvas = struct {
    pixels: []u32,
    stride: u32,

    fn init(alloc: std.mem.Allocator, w: u32, h: u32, pad: u32, guard_row: bool) !TestCanvas {
        const stride = w + pad;
        const rows = h + @as(u32, @intFromBool(guard_row));
        const pixels = try alloc.alloc(u32, @as(usize, stride) * rows);
        @memset(pixels, guard_color);
        return .{ .pixels = pixels, .stride = stride };
    }

    fn deinit(self: *TestCanvas, alloc: std.mem.Allocator) void {
        alloc.free(self.pixels);
    }

    fn canvas(self: *TestCanvas, w: u32, h: u32) Canvas {
        return .{
            .pixels = self.pixels[0 .. @as(usize, self.stride) * h],
            .width = w,
            .height = h,
            .stride = self.stride,
            .seconds = 0,
        };
    }

    fn checkGuards(self: *TestCanvas, w: u32, h: u32, guard_row: bool) !void {
        const stride: usize = self.stride;
        for (0..@as(usize, @intCast(h))) |y| {
            const row = self.pixels[y * stride ..][0..stride];
            for (row[@intCast(w)..]) |v| try testing.expectEqual(guard_color, v);
        }
        if (guard_row) {
            const row = self.pixels[h * stride ..][0..stride];
            for (row) |v| try testing.expectEqual(guard_color, v);
        }
    }
};

fn setup(w: u32, h: u32, pad: u32, guard_row: bool, arena: *std.heap.ArenaAllocator, tc: *TestCanvas) !Painter {
    tc.* = try TestCanvas.init(testing.allocator, w, h, pad, guard_row);
    return .{ .canvas = tc.canvas(w, h), .scale = 1, .arena = arena.allocator() };
}

test "guards untouched and pixel format at varied sizes with fixed seed" {
    var prng = std.Random.DefaultPrng.init(0x5EED);
    var rng = prng.random();
    const sizes = [_][2]u32{ .{ 1, 1 }, .{ 2, 1 }, .{ 1, 3 }, .{ 7, 5 }, .{ 64, 48 } };
    for (sizes) |size| {
        const w = size[0];
        const h = size[1];
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        var tc: TestCanvas = undefined;
        var p = try setup(w, h, 3, true, &arena, &tc);
        defer tc.deinit(testing.allocator);
        p.background(0x102030);
        var pts: [8]types.Point = undefined;
        for (0..64) |_| {
            const n = rng.uintLessThan(usize, 8);
            for (0..n) |i| {
                const x = (rng.float(f32) * 2.0 - 0.5) * @as(f32, @floatFromInt(w));
                const y = (rng.float(f32) * 2.0 - 0.5) * @as(f32, @floatFromInt(h));
                pts[i] = .{ x, y };
            }
            const color: u32 = rng.int(u32) & 0xffffff;
            if (rng.boolean()) {
                try p.fill(pts[0..n], color);
            } else {
                try p.stroke(pts[0..n], rng.boolean(), rng.float(f32) * 4.0, color);
            }
        }
        for (0..@as(usize, @intCast(h))) |y| {
            for (p.canvas.row(y)) |v| try testing.expect(v <= 0xffffff);
        }
        try tc.checkGuards(w, h, true);
    }
}

test "fractional square has exact coverage" {
    const w = 5;
    const h = 5;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var tc: TestCanvas = undefined;
    var p = try setup(w, h, 2, true, &arena, &tc);
    defer tc.deinit(testing.allocator);
    p.background(0);
    const sq = [_]types.Point{
        .{ 0.25, 0.25 }, .{ 2.75, 0.25 }, .{ 2.75, 2.75 }, .{ 0.25, 2.75 },
    };
    try p.fill(&sq, 0xffffff);
    const cov = [3]f64{ 0.75, 1.0, 0.75 };
    for (0..3) |y| {
        for (0..3) |x| {
            const area = cov[x] * cov[y];
            const a: u32 = @intFromFloat(area * 255.0 + 0.5);
            const expected = (a << 16) | (a << 8) | a;
            try testing.expectEqual(expected, p.canvas.row(y)[x]);
        }
    }
    for (0..3) |i| {
        try testing.expectEqual(@as(u32, 0), p.canvas.row(i)[3]);
        try testing.expectEqual(@as(u32, 0), p.canvas.row(3)[i]);
    }
    try tc.checkGuards(w, h, true);
}

test "stroke line has the right width" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var tc: TestCanvas = undefined;
    var p = try setup(12, 9, 2, true, &arena, &tc);
    defer tc.deinit(testing.allocator);
    p.background(0);
    const line = [_]types.Point{ .{ 1.0, 4.0 }, .{ 11.0, 4.0 } };
    try p.stroke(&line, false, 2.0, 0xffffff);
    for (2..10) |x| {
        try testing.expectEqual(@as(u32, 0), p.canvas.row(2)[x]);
        try testing.expectEqual(@as(u32, 0xffffff), p.canvas.row(3)[x]);
        try testing.expectEqual(@as(u32, 0xffffff), p.canvas.row(4)[x]);
        try testing.expectEqual(@as(u32, 0), p.canvas.row(5)[x]);
    }
    var sum: u32 = 0;
    for (0..9) |y| sum += (p.canvas.row(y)[6] >> 16) & 0xff;
    try testing.expectEqual(@as(u32, 2 * 255), sum);
    try tc.checkGuards(12, 9, true);
}

test "self-overlapping stroke blends once and is uniform" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var tc1: TestCanvas = undefined;
    var p1 = try setup(16, 12, 1, true, &arena, &tc1);
    defer tc1.deinit(testing.allocator);
    var tc2: TestCanvas = undefined;
    var p2 = try setup(16, 12, 1, true, &arena, &tc2);
    defer tc2.deinit(testing.allocator);
    p1.background(0);
    p2.background(0);
    const once = [_]types.Point{ .{ 2.0, 5.0 }, .{ 14.0, 5.0 } };
    const twice = [_]types.Point{ .{ 2.0, 5.0 }, .{ 14.0, 5.0 }, .{ 2.0, 5.0 } };
    try p1.stroke(&once, false, 1.0, 0xffffff);
    try p2.stroke(&twice, false, 1.0, 0xffffff);
    for (0..12) |y| {
        for (0..16) |x| try testing.expectEqual(p1.canvas.row(y)[x], p2.canvas.row(y)[x]);
    }
    try testing.expectEqual(@as(u32, 0x808080), p1.canvas.row(4)[8]);
    try testing.expectEqual(@as(u32, 0x808080), p1.canvas.row(5)[8]);
}

test "empty, one point, far away and clipped shapes are fine" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var tc: TestCanvas = undefined;
    var p = try setup(8, 8, 3, true, &arena, &tc);
    defer tc.deinit(testing.allocator);
    p.background(0x000000);
    try p.fill(&.{}, 0xff0000);
    try p.fill(&.{.{ 1, 1 }}, 0xff0000);
    try p.fill(&.{ .{ 1, 1 }, .{ 2, 2 } }, 0xff0000);
    try p.stroke(&.{}, false, 2, 0xff0000);
    try p.stroke(&.{}, true, 2, 0xff0000);
    const far_sq = [_]types.Point{
        .{ 1e6, 1e6 }, .{ 1e6 + 2.0, 1e6 }, .{ 1e6 + 2.0, 1e6 + 2.0 }, .{ 1e6, 1e6 + 2.0 },
    };
    try p.fill(&far_sq, 0xff0000);
    const far_line = [_]types.Point{ .{ -1e5, -1e5 }, .{ -1e5 + 3.0, -1e5 + 3.0 } };
    try p.stroke(&far_line, false, 2, 0xff0000);
    for (0..8) |y| for (0..8) |x| try testing.expectEqual(@as(u32, 0), p.canvas.row(y)[x]);

    const dot = [_]types.Point{.{ 4.0, 4.0 }};
    try p.stroke(&dot, false, 2.0, 0xffffff);
    var lit: usize = 0;
    for (0..8) |y| for (0..8) |x| {
        const v = p.canvas.row(y)[x];
        try testing.expect(v <= 0xffffff);
        if (v != 0) lit += 1;
    };
    try testing.expect(lit > 0);

    const out_sq = [_]types.Point{
        .{ -1.5, -1.5 }, .{ 2.5, -1.5 }, .{ 2.5, 2.5 }, .{ -1.5, 2.5 },
    };
    var arena2 = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena2.deinit();
    var tc2: TestCanvas = undefined;
    var p2 = try setup(4, 4, 1, true, &arena2, &tc2);
    defer tc2.deinit(testing.allocator);
    p2.background(0);
    try p2.fill(&out_sq, 0xffffff);
    try testing.expectEqual(@as(u32, 0xffffff), p2.canvas.row(0)[0]);
    try testing.expectEqual(@as(u32, 0xffffff), p2.canvas.row(1)[1]);
    try testing.expectEqual(@as(u32, 0x404040), p2.canvas.row(2)[2]);
    try testing.expectEqual(@as(u32, 0), p2.canvas.row(3)[3]);
    try tc2.checkGuards(4, 4, true);
}

test "even-odd fill handles a self-intersecting outline" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var tc: TestCanvas = undefined;
    var p = try setup(4, 4, 1, true, &arena, &tc);
    defer tc.deinit(testing.allocator);
    p.background(0);
    const bow = [_]types.Point{
        .{ 0, 0 }, .{ 4, 4 }, .{ 0, 4 }, .{ 4, 0 },
    };
    try p.fill(&bow, 0xffffff);
    var total: usize = 0;
    for (0..4) |y| {
        for (p.canvas.row(y)) |v| total += (v >> 16) & 0xff;
    }
    const expected: usize = @intFromFloat(8.0 * 255.0);
    try testing.expect(@abs(@as(isize, @intCast(total)) - @as(isize, @intCast(expected))) <= 8);
}
