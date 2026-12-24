//! `--ui DIR`: serve the page files from a folder instead of the copies built into md-bar, and
//! reload the open pages when one of them is saved.

const std = @import("std");
const Allocator = std.mem.Allocator;
const linux = std.os.linux;
const os = @import("sysinfo").os;

/// The file in `dir` named like the request path (`/bar.js`), if there is one. Only paths
/// from md-bar's own table of files get here, never ones taken from a request.
pub fn read(arena: Allocator, io: std.Io, dir: []const u8, path: []const u8) ?[]u8 {
    const full = std.fs.path.join(arena, &.{ dir, path }) catch return null;
    return std.Io.Dir.cwd().readFileAlloc(io, full, arena, .limited(1024 * 1024)) catch null;
}

/// Runs on one of aerogel's loops.
pub const Watcher = struct {
    fd: c_int,
    on_change: *const fn (ctx: ?*anyopaque) void,
    ctx: ?*anyopaque,
    /// When to report a change.
    at: ?i64 = null,

    pub fn init(allocator: Allocator, dir: []const u8, on_change: *const fn (ctx: ?*anyopaque) void, ctx: ?*anyopaque) !Watcher {
        const path = try allocator.dupeSentinel(u8, dir, 0);
        defer allocator.free(path);
        const self: Watcher = .{ .fd = os.inotify(), .on_change = on_change, .ctx = ctx };
        errdefer self.deinit();
        // Editors either write in place or rename a new file over the old one.
        if (!os.addWatch(self.fd, path, linux.IN.CLOSE_WRITE | linux.IN.MOVED_TO)) return error.InotifyFailed;
        return self;
    }

    pub fn deinit(self: Watcher) void {
        if (self.fd >= 0) _ = std.c.close(self.fd);
    }

    pub fn pollfds(self: *const Watcher) [1]std.posix.pollfd {
        return .{os.readable(self.fd)};
    }

    pub fn deadline(self: *const Watcher) ?i64 {
        return self.at;
    }

    pub fn step(self: *Watcher, fds: []const std.posix.pollfd, now: i64) void {
        // A save can be several events: report once they have stopped.
        if (fds[0].revents != 0 and os.drain(self.fd)) self.at = now + 100;
        if (now < self.at orelse return) return;
        self.at = null;
        self.on_change(self.ctx);
    }
};
