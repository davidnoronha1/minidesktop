//! Shorthand for descriptors, inotify and the clock, for sources on aerogel's loops.

const std = @import("std");
const c = std.c;
const linux = std.os.linux;

pub fn readable(fd: c_int) std.posix.pollfd {
    return .{ .fd = fd, .events = std.posix.POLL.IN, .revents = 0 };
}

/// Empty a non-blocking descriptor. True if there was anything in it.
pub fn drain(fd: c_int) bool {
    var buf: [4096]u8 = undefined;
    var any = false;
    while (c.read(fd, &buf, buf.len) > 0) any = true;
    return any;
}

/// A non-blocking inotify descriptor, or -1, which poll() ignores.
pub fn inotify() c_int {
    const rc = linux.inotify_init1(linux.IN.CLOEXEC | linux.IN.NONBLOCK);
    return if (linux.errno(rc) == .SUCCESS) @intCast(rc) else -1;
}

/// Watching the same file again changes nothing. False if it can't be watched.
pub fn addWatch(fd: c_int, path: [*:0]const u8, mask: u32) bool {
    return fd >= 0 and linux.errno(linux.inotify_add_watch(fd, path, mask)) == .SUCCESS;
}

/// Milliseconds on the clock the loops' deadlines are set in.
pub fn milliseconds(io: std.Io) i64 {
    return std.Io.Timestamp.now(io, .awake).toMilliseconds();
}

/// The first of several deadlines; null if there is none.
pub fn earliest(deadlines: []const ?i64) ?i64 {
    var first: ?i64 = null;
    for (deadlines) |deadline| {
        const at = deadline orelse continue;
        first = if (first) |f| @min(f, at) else at;
    }
    return first;
}

/// True once `now` reaches `at`.
pub fn due(at: ?i64, now: i64) bool {
    return if (at) |t| now >= t else false;
}

/// Close `*fd` if open and reset it to -1.
pub fn closeFd(fd: *c_int) void {
    if (fd.* >= 0) {
        _ = c.close(fd.*);
        fd.* = -1;
    }
}
