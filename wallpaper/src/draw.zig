//! What the wallpaper looks like: a cellular automaton. This is the file to play with; main.zig
//! keeps one `Drawing` per screen and calls `draw` when it's time for the next picture.

const std = @import("std");
const Canvas = @import("Canvas.zig");
const Automaton = @import("Automaton.zig");

/// Each is also a command line flag, such as `--px 2`. Fields added here become flags too.
pub const Options = struct {
    /// Pixels per cell, each way.
    px: u16 = 4,
    /// Generations per second. 0 is every frame of the screen.
    fps: u16 = 30,
};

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
    options: Options = .{},
    cells: ?Automaton = null,
    random: std.Random.DefaultPrng = undefined,
    generation: usize = 0,

    /// Set every pixel: they start with whatever an earlier picture left there.
    /// Returns when to draw again, or `.still` to leave it at this one, which then costs nothing.
    pub fn draw(d: *Drawing, canvas: Canvas) !Canvas.Next {
        const cell: usize = @max(1, d.options.px);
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
            switch (cell) {
                // Compiled for each common size, which is up to twice as fast.
                inline 1...8 => |size| paintRow(size, first, cells.row(y)),
                else => paintRow(cell, first, cells.row(y)),
            }
            for (y * cell + 1..@min((y + 1) * cell, canvas.height)) |line| @memcpy(canvas.row(line), first);
        }
        const fps: f64 = @floatFromInt(d.options.fps);
        return .{ .after = if (fps == 0) 0 else 1 / fps };
    }

    pub fn deinit(d: *Drawing) void {
        if (d.cells) |*cells| cells.deinit(alloc);
        d.cells = null;
    }
};

/// One line of pixels, `cell` of them for each value. The last may be cut off.
inline fn paintRow(cell: usize, line: []u32, values: []const u8) void {
    const whole = line.len / cell;
    for (values[0..whole], 0..) |value, x| {
        for (line[x * cell ..][0..cell]) |*pixel| pixel.* = palette[value];
    }
    if (whole < values.len) @memset(line[whole * cell ..], palette[values[whole]]);
}

/// `from` to `to`, at `at` of 255.
fn mix(from: u32, to: u32, at: u32) u32 {
    var color: u32 = 0;
    for ([_]u5{ 16, 8, 0 }) |shift| {
        color |= ((from >> shift & 0xff) * (255 - at) + (to >> shift & 0xff) * at) / 255 << shift;
    }
    return color;
}
