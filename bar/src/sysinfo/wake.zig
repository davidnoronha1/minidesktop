//! A pipe that interrupts a thread waiting in poll().

const std = @import("std");
const c = std.c;
const linux = std.os.linux;

pub const Wake = struct {
    fds: [2]c_int,

    pub fn init() !Wake {
        var fds: [2]c_int = undefined;
        // Not inherited by the programs that get started.
        if (linux.errno(linux.pipe2(&fds, .{ .CLOEXEC = true, .NONBLOCK = true })) != .SUCCESS) return error.PipeFailed;
        return .{ .fds = fds };
    }

    pub fn deinit(self: Wake) void {
        for (self.fds) |fd| _ = c.close(fd);
    }

    pub fn signal(self: Wake) void {
        _ = c.write(self.fds[1], "x", 1);
    }

    /// Forget the signals so far.
    pub fn clear(self: Wake) void {
        _ = drain(self.fds[0]);
    }

    pub fn pollfd(self: Wake) std.posix.pollfd {
        return readable(self.fds[0]);
    }
};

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
