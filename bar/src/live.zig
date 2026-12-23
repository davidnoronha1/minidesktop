//! `--ui DIR`: serve the page files from a folder instead of the copies built into md-bar, and
//! reload the open pages when one of them is saved.

const std = @import("std");
const Allocator = std.mem.Allocator;
const linux = std.os.linux;
const c = std.c;
const wake = @import("sysinfo").wake;

/// The file in `dir` named like the request path (`/bar.js`), if there is one. Only paths
/// from md-bar's own table of files get here, never ones taken from a request.
pub fn read(arena: Allocator, io: std.Io, dir: []const u8, path: []const u8) ?[]u8 {
    const full = std.fs.path.join(arena, &.{ dir, path }) catch return null;
    return std.Io.Dir.cwd().readFileAlloc(io, full, arena, .limited(1024 * 1024)) catch null;
}

pub const Watcher = struct {
    allocator: Allocator,
    fd: c_int,
    wake: wake.Wake,
    on_change: *const fn (ctx: ?*anyopaque) void,
    ctx: ?*anyopaque,
    thread: std.Thread = undefined,

    pub fn start(allocator: Allocator, dir: []const u8, on_change: *const fn (ctx: ?*anyopaque) void, ctx: ?*anyopaque) !*Watcher {
        const path = try allocator.dupeSentinel(u8, dir, 0);
        defer allocator.free(path);

        const fd = wake.inotify();
        if (fd < 0) return error.InotifyFailed;
        errdefer _ = c.close(fd);
        // Editors either write in place or rename a new file over the old one.
        if (!wake.addWatch(fd, path, linux.IN.CLOSE_WRITE | linux.IN.MOVED_TO)) return error.InotifyFailed;

        const self = try allocator.create(Watcher);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .fd = fd, .wake = undefined, .on_change = on_change, .ctx = ctx };
        self.wake = try .init();
        errdefer self.wake.deinit();
        self.thread = try std.Thread.spawn(.{}, runLoop, .{self});
        return self;
    }

    pub fn stop(self: *Watcher) void {
        self.wake.signal();
        self.thread.join();
        self.wake.deinit();
        _ = c.close(self.fd);
        self.allocator.destroy(self);
    }

    fn runLoop(self: *Watcher) void {
        var fds = [2]std.posix.pollfd{ wake.readable(self.fd), self.wake.pollfd() };
        var dirty = false;
        while (true) {
            // A save can be several events: report once they have stopped.
            const ready = c.poll(&fds, fds.len, if (dirty) 100 else -1);
            if (ready < 0) continue;
            if (fds[1].revents != 0) return;
            if (ready == 0) {
                dirty = false;
                self.on_change(self.ctx);
                continue;
            }
            if (!wake.drain(self.fd)) return;
            dirty = true;
        }
    }
};
