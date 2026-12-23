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
