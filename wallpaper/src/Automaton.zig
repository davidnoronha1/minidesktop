//! A life-like cellular automaton on a grid whose edges wrap around.

const std = @import("std");
const Automaton = @This();

/// Cells computed at a time.
const lanes = std.simd.suggestVectorLength(u8) orelse 16;
const Cells = @Vector(lanes, u8);
const Bools = @Vector(lanes, bool);

/// Neighbour counts, of 8, that give a dead cell life and that keep a live one alive.
pub const Rule = struct { born: []const u8, survives: []const u8 };

/// A live cell. Anything lower is dead, fading to 0.
pub const alive = 255;

columns: usize,
rows: usize,
/// Of a row in memory: the cells between two borders, rounded up to whole vectors.
stride: usize,
/// With a border row above and below. `next` is swapped in by each step.
cells: []u8,
next: []u8,

pub fn init(alloc: std.mem.Allocator, columns: usize, rows: usize) !Automaton {
    const stride = std.mem.alignForward(usize, columns, lanes) + 2;
    const cells = try alloc.alloc(u8, stride * (rows + 2));
    errdefer alloc.free(cells);
    const next = try alloc.alloc(u8, cells.len);
    @memset(cells, 0);
    @memset(next, 0);
    return .{ .columns = columns, .rows = rows, .stride = stride, .cells = cells, .next = next };
}

pub fn deinit(a: *Automaton, alloc: std.mem.Allocator) void {
    alloc.free(a.cells);
    alloc.free(a.next);
}

pub fn row(a: *const Automaton, y: usize) []u8 {
    return a.cells[(y + 1) * a.stride + 1 ..][0..a.columns];
}

/// Give each cell of a rectangle life by a coin toss.
pub fn scatter(a: *Automaton, random: std.Random, x: usize, y: usize, width: usize, height: usize) void {
    for (y..y + height) |cy| {
        for (x..x + width) |cx| {
            if (random.boolean()) a.row(cy % a.rows)[cx % a.columns] = alive;
        }
    }
}

/// One generation. Dead cells lose `fade` until they reach 0.
pub fn step(a: *Automaton, comptime rule: Rule, fade: u8) void {
    a.wrapEdges();
    const s = a.stride;
    for (1..a.rows + 1) |y| {
        var x: usize = 1;
        while (x <= a.columns) : (x += lanes) {
            const at = y * s + x;
            var neighbours: Cells = @splat(0);
            inline for (.{ at - s - 1, at - s, at - s + 1, at - 1, at + 1, at + s - 1, at + s, at + s + 1 }) |i| {
                neighbours += @intFromBool(a.load(i) == @as(Cells, @splat(alive)));
            }
            const old = a.load(at);
            const lives = @select(bool, old == @as(Cells, @splat(alive)), oneOf(neighbours, rule.survives), oneOf(neighbours, rule.born));
            a.next[at..][0..lanes].* = @select(u8, lives, @as(Cells, @splat(alive)), old -| @as(Cells, @splat(fade)));
        }
    }
    std.mem.swap([]u8, &a.cells, &a.next);
}

fn load(a: *const Automaton, i: usize) Cells {
    return a.cells[i..][0..lanes].*;
}

fn oneOf(counts: Cells, comptime wanted: []const u8) Bools {
    var any: Bools = @splat(false);
    inline for (wanted) |count| any = any | (counts == @as(Cells, @splat(count)));
    return any;
}

/// Copy each edge to the border on the opposite side.
fn wrapEdges(a: *Automaton) void {
    const s = a.stride;
    for (1..a.rows + 1) |y| {
        const line = a.cells[y * s ..][0..s];
        line[0] = line[a.columns];
        line[a.columns + 1] = line[1];
    }
    @memcpy(a.cells[0..s], a.cells[a.rows * s ..][0..s]);
    @memcpy(a.cells[(a.rows + 1) * s ..][0..s], a.cells[s..][0..s]);
}
