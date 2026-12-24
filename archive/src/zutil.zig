// Small libc-level helpers shared by the Zig modules.

const std = @import("std");

const c = @import("c");

/// The part after the last '/'. Unlike std.fs.path.basename, "a/b/" gives "".
pub fn basename(path: []const u8) []const u8 {
    return if (std.mem.lastIndexOfScalar(u8, path, '/')) |i| path[i + 1 ..] else path;
}

/// `mkdir -p` with `mode`; existing components are fine.
pub fn makePath(path: []const u8, mode: c.mode_t) error{ PathTooLong, StaleMount, IoError }!void {
    var buf: [4096]u8 = undefined;
    if (path.len >= buf.len) return error.PathTooLong;
    @memcpy(buf[0..path.len], path);
    buf[path.len] = 0;

    var i: usize = 1;
    while (i <= path.len) : (i += 1) {
        if (i == path.len or buf[i] == '/') {
            const saved = buf[i];
            buf[i] = 0;
            if (c.mkdir(&buf, mode) != 0) {
                const e = std.c._errno().*;
                if (e == c.ENOTCONN) return error.StaleMount;
                if (e != c.EEXIST) return error.IoError;
            }
            buf[i] = saved;
        }
    }
}

/// Writes all of `data` to `fd`, retrying on EINTR. Returns false on any other failure.
pub fn writeAll(fd: i32, data: []const u8) bool {
    var off: usize = 0;
    while (off < data.len) {
        const n = c.write(fd, data.ptr + off, data.len - off);
        if (n < 0 and std.c._errno().* == c.EINTR) continue;
        if (n <= 0) return false;
        off += @intCast(n);
    }
    return true;
}

/// The exit code in a waitpid status, or -1 if the child did not exit normally.
pub fn exitCode(wstatus: c_int) i32 {
    const s: u32 = @bitCast(wstatus);
    const W = std.os.linux.W;
    return if (W.IFEXITED(s)) W.EXITSTATUS(s) else -1;
}

/// Zeroes a password before freeing it.
pub fn freeSecret(allocator: std.mem.Allocator, secret: []u8) void {
    std.crypto.secureZero(u8, secret);
    allocator.free(secret);
}

pub fn openDir(allocator: std.mem.Allocator, path: []const u8) !i32 {
    const z = try allocator.dupeSentinel(u8, path, 0);
    defer allocator.free(z);
    const fd = c.open(z.ptr, c.O_RDONLY | c.O_DIRECTORY | c.O_CLOEXEC);
    return if (fd < 0) error.OpenDirFailed else fd;
}

pub fn readLink(allocator: std.mem.Allocator, path: []const u8) ![:0]u8 {
    var buf: [4096]u8 = undefined;
    const z = try allocator.dupeSentinel(u8, path, 0);
    defer allocator.free(z);
    const n = c.readlink(z.ptr, &buf, buf.len);
    if (n < 0) return error.ReadlinkFailed;
    return allocator.dupeSentinel(u8, buf[0..@intCast(n)], 0);
}

pub const max_clashes = 10000;

/// `name`, or `name.N` for the Nth retry after a clash.
pub fn clashCandidate(allocator: std.mem.Allocator, name: []const u8, n: usize) ![:0]u8 {
    if (n == 0) return allocator.dupeSentinel(u8, name, 0);
    return std.fmt.allocPrintSentinel(allocator, "{s}.{d}", .{ name, n }, 0);
}

/// The first of `name`, `name.1`, `name.2`... that does not exist in `dir_fd`.
pub fn nonClashName(allocator: std.mem.Allocator, dir_fd: i32, name: []const u8) ![:0]u8 {
    for (0..max_clashes) |i| {
        const cand = try clashCandidate(allocator, name, i);
        errdefer allocator.free(cand);
        if (cand.len >= 512) return error.PathTooLong;
        var st: c.struct_stat = undefined;
        if (c.fstatat(dir_fd, cand.ptr, &st, c.AT_SYMLINK_NOFOLLOW) != 0) return cand;
        allocator.free(cand);
    }
    return error.NameConflict;
}
