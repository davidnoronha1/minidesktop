// Small helpers shared by the modules.

const std = @import("std");

const c = @import("c");

/// For the whole program; `main` sets it before anything else runs.
pub var io: std.Io = undefined;

/// The part after the last '/'. Unlike std.fs.path.basename, "a/b/" gives "".
pub fn basename(path: []const u8) []const u8 {
    return if (std.mem.lastIndexOfScalar(u8, path, '/')) |i| path[i + 1 ..] else path;
}

pub fn nowMs() i64 {
    return std.Io.Timestamp.now(io, .awake).toMilliseconds();
}

pub fn sleepMs(ms: i64) void {
    io.sleep(.fromMilliseconds(ms), .awake) catch {};
}

/// Waits for a broadcast or for `ms`, whichever comes first.
pub fn waitMs(cond: *std.Io.Condition, mutex: *std.Io.Mutex, ms: i64) void {
    cond.waitTimeout(io, mutex, .{ .duration = .{ .raw = .fromMilliseconds(ms), .clock = .awake } }) catch {};
}

/// Starts a program that outlives this one, without its terminal.
pub fn spawnDetached(argv: []const []const u8) !std.process.Child {
    return std.process.spawn(io, .{ .argv = argv, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore, .pgid = 0 });
}

/// The exit code of `child` if it has ended (-1 if a signal ended it), without waiting for it.
pub fn exitCode(child: *std.process.Child) ?i32 {
    var status: c_int = 0;
    if (c.waitpid(child.id orelse return null, &status, c.WNOHANG) != child.id) return null;
    child.id = null;
    const s: u32 = @bitCast(status);
    const W = std.os.linux.W;
    return if (W.IFEXITED(s)) W.EXITSTATUS(s) else -1;
}

/// Zeroes a password before freeing it.
pub fn freeSecret(allocator: std.mem.Allocator, secret: []u8) void {
    std.crypto.secureZero(u8, secret);
    allocator.free(secret);
}

pub const max_clashes = 10000;

/// `name`, or `name.N` for the Nth retry after a clash.
pub fn clashCandidate(allocator: std.mem.Allocator, name: []const u8, n: usize) ![]u8 {
    if (n == 0) return allocator.dupe(u8, name);
    return std.fmt.allocPrint(allocator, "{s}.{d}", .{ name, n });
}

/// The first of `name`, `name.1`, `name.2`... that does not exist in `dir`.
pub fn nonClashName(allocator: std.mem.Allocator, dir: std.Io.Dir, name: []const u8) ![]u8 {
    for (0..max_clashes) |i| {
        const cand = try clashCandidate(allocator, name, i);
        errdefer allocator.free(cand);
        _ = dir.statFile(io, cand, .{ .follow_symlinks = false }) catch |err| switch (err) {
            error.FileNotFound => return cand,
            else => return err,
        };
        allocator.free(cand);
    }
    return error.NameConflict;
}
