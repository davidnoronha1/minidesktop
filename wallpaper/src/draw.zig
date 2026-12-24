//! What the wallpaper looks like: a cellular automaton. This is the file to play with; main.zig
//! keeps one `Drawing` per screen and calls `draw` when it's time for the next picture.

const std = @import("std");
const Canvas = @import("Canvas.zig");
const Automaton = @import("Automaton.zig");

/// Pixels per cell, each way. 1 also works.
const cell = 4;
const generations_per_second = 30;
/// Conway's Game of Life. Others to try: HighLife is born 3, 6 and survives 2, 3; Day & Night is
/// born 3, 6, 7, 8 and survives 3, 4, 6, 7, 8.
const rule: Automaton.Rule = .{ .born = &.{3}, .survives = &.{ 2, 3 } };
/// How much a dead cell's trail loses per generation, of 255.
const fade = 6;
/// Life settles down, so a patch of random cells lands somewhere every so many generations.
const generations_per_patch = 15;
const patch = 12;

const background = 0x11111b;
const trail = 0x45375e;
const live = 0xcba6f7;

/// The colour of each cell value.
const palette: [256]u32 = colors: {
    @setEvalBranchQuota(10_000);
    var colors: [256]u32 = undefined;
    for (&colors, 0..) |*color, value| color.* = mix(background, trail, value);
    colors[Automaton.alive] = live;
    break :colors colors;
};

const alloc = std.heap.smp_allocator;

pub const Drawing = struct {
    cells: ?Automaton = null,
    random: std.Random.DefaultPrng = undefined,
    generation: usize = 0,

    /// Set every pixel: they start with whatever an earlier picture left there.
    /// Returns when to draw again, or `.still` to leave it at this one, which then costs nothing.
    pub fn draw(d: *Drawing, canvas: Canvas) !Canvas.Next {
        // Rounded up: the last cells may be cut off.
        const columns = (canvas.width + cell - 1) / cell;
        const rows = (canvas.height + cell - 1) / cell;
        if (d.cells) |cells| {
            if (cells.columns != columns or cells.rows != rows) d.deinit();
        }
        if (d.cells == null) {
            d.cells = try .init(alloc, columns, rows);
            d.random = .init(@bitCast(canvas.seconds));
            d.cells.?.scatter(d.random.random(), 0, 0, columns, rows);
        }
        const cells = &d.cells.?;

        cells.step(rule, fade);
        d.generation += 1;
        if (d.generation % generations_per_patch == 0) {
            const random = d.random.random();
            cells.scatter(random, random.uintLessThan(usize, columns), random.uintLessThan(usize, rows), patch, patch);
        }

        for (0..rows) |y| {
            const first = canvas.row(y * cell);
            for (cells.row(y), 0..) |value, x| {
                const start = x * cell;
                if (start + cell <= first.len) {
                    first[start..][0..cell].* = @splat(palette[value]);
                } else {
                    @memset(first[start..], palette[value]);
                }
            }
            for (y * cell + 1..@min((y + 1) * cell, canvas.height)) |line| @memcpy(canvas.row(line), first);
        }
        return .{ .after = 1.0 / @as(f64, generations_per_second) };
    }

    pub fn deinit(d: *Drawing) void {
        if (d.cells) |*cells| cells.deinit(alloc);
        d.cells = null;
    }
};

/// `from` to `to`, at `at` of 255.
fn mix(from: u32, to: u32, at: u32) u32 {
    var color: u32 = 0;
    for ([_]u5{ 16, 8, 0 }) |shift| {
        color |= ((from >> shift & 0xff) * (255 - at) + (to >> shift & 0xff) * at) / 255 << shift;
    }
    return color;
}
