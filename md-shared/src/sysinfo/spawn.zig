const std = @import("std");

/// Run a command and capture stdout (up to max_bytes). Returns owned slice.
pub fn runCapture(
    allocator: std.mem.Allocator,
    io: std.Io,
    argv: []const []const u8,
    max_bytes: usize,
) ![]u8 {
    const res = try std.process.run(allocator, io, .{
        .argv = argv,
        .stdout_limit = .limited(max_bytes),
        .stderr_limit = .limited(4096),
    });
    defer allocator.free(res.stderr);
    errdefer allocator.free(res.stdout);
    if (res.term != .exited or res.term.exited != 0) return error.CommandFailed;
    return res.stdout;
}
