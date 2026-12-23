//! Reading the small text files under /sys.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The trimmed contents, or null if missing or empty.
pub fn text(arena: Allocator, io: std.Io, dir: []const u8, file: []const u8) ?[]const u8 {
    const path = std.fs.path.join(arena, &.{ dir, file }) catch return null;
    const raw = std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(256)) catch return null;
    const trimmed = std.mem.trim(u8, raw, " \t\r\n");
    return if (trimmed.len > 0) trimmed else null;
}

/// Without its sign: some firmware reports a negative current while discharging.
pub fn number(arena: Allocator, io: std.Io, dir: []const u8, file: []const u8) ?u64 {
    const value = std.fmt.parseInt(i64, text(arena, io, dir, file) orelse return null, 10) catch return null;
    return @abs(value);
}

/// The path of the device in `class` that `score` rates highest; null leaves one out.
pub fn findDevice(
    arena: Allocator,
    io: std.Io,
    class: []const u8,
    score: *const fn (arena: Allocator, io: std.Io, path: []const u8) ?u32,
) ?[:0]const u8 {
    var dir = std.Io.Dir.openDirAbsolute(io, class, .{ .iterate = true }) catch return null;
    defer dir.close(io);
    var best: ?[:0]const u8 = null;
    var best_score: u32 = 0;
    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        const path = std.fmt.allocPrintSentinel(arena, "{s}/{s}", .{ class, entry.name }, 0) catch return best;
        const rating = score(arena, io, path) orelse continue;
        if (best != null and rating <= best_score) continue;
        best = path;
        best_score = rating;
    }
    return best;
}
