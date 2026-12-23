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

/// The path of the first device in `class` that `accept` takes; one named in `preferred` wins.
pub fn findDevice(
    arena: Allocator,
    io: std.Io,
    class: []const u8,
    preferred: []const []const u8,
    accept: *const fn (name: []const u8) bool,
) ?[:0]const u8 {
    var dir = std.Io.Dir.openDirAbsolute(io, class, .{ .iterate = true }) catch return null;
    defer dir.close(io);
    var found: ?[:0]const u8 = null;
    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        if (!accept(entry.name)) continue;
        const wanted = for (preferred) |name| {
            if (std.mem.eql(u8, name, entry.name)) break true;
        } else false;
        if (found == null or wanted) {
            found = std.fmt.allocPrintSentinel(arena, "{s}/{s}", .{ class, entry.name }, 0) catch return found;
        }
        if (wanted) break;
    }
    return found;
}
