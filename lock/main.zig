//! md-lock policy and presentation. Only the native worker verifies input.
const std = @import("std");
const linux = std.os.linux;
const session = @import("session_lock.zig");
const auth = @import("auth.zig");
const Keyboard = @import("Keyboard.zig");
const draw = @import("draw.zig");

fn milliseconds() i64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return ts.sec * 1000 + @divTrunc(ts.nsec, 1_000_000);
}

const enter_ms = 340;
const enter_visibility = 0.4;
const exit_ms = 240;

const App = struct {
    worker: *auth.Worker,
    notify: ?c_int,
    input: Keyboard,
    dirty: bool = true,
    failed_until: i64 = 0,
    clear_at: i64 = 0,
    minute: i64 = -1,
    entered_at: ?i64 = null,
    exit_at: ?i64 = null,
    visibility: f64 = enter_visibility,
    exit_visibility: f64 = 1,

    fn dots(app: *App) usize {
        var count: usize = 0;
        for (app.input.secret[0..app.input.length]) |byte| {
            if (byte & 0xc0 != 0x80) count += 1;
        }
        return count;
    }

    fn status(app: *App) draw.Status {
        if (app.exit_at != null) return .unlocked;
        if (app.worker.pending) return .checking;
        if (app.input.state == null) return .unavailable;
        if (app.failed_until != 0) return .failed;
        if (app.input.overflow) return .overflow;
        return if (app.input.length > 0) .typing else .idle;
    }

    pub fn locked(app: *App) void {
        app.entered_at = milliseconds();
        if (app.notify) |fd| {
            _ = linux.sendto(fd, "L", 1, linux.MSG.NOSIGNAL, null, 0);
            _ = linux.close(fd);
            app.notify = null;
        }
    }

    pub fn paint(app: *App, pixels: []u8, w: u32, h: u32) void {
        draw.paint(pixels, w, h, app.status(), app.input.caps, app.dots(), app.visibility);
    }

    pub fn keyboard(app: *App, event: session.KeyboardEvent) !void {
        const before = app.status();
        const caps = app.input.caps;
        const length = app.input.length;
        switch (event) {
            .keymap => |map| app.input.keymap(map.fd, map.format, map.size) catch |err| {
                std.log.err("keyboard unavailable: {t}", .{err});
            },
            .removed => app.input.reset(),
            .leave => app.input.clear(),
            .modifiers => |m| app.input.modifiers(m.depressed, m.latched, m.locked, m.group),
            .press => |key| {
                if (app.worker.pending or app.failed_until != 0) return;
                switch (app.input.press(key)) {
                    .none => return,
                    .edit => app.clear_at = milliseconds() + 15000,
                    .submit => {
                        defer app.input.clear();
                        try app.worker.submit();
                        app.clear_at = 0;
                    },
                }
            },
        }
        if (before != app.status() or caps != app.input.caps or length != app.input.length) app.dirty = true;
    }

    pub fn authFd(app: *App) c_int {
        return app.worker.fd;
    }

    pub fn authenticate(app: *App) !session.Decision {
        if (try app.worker.result()) {
            app.exit_visibility = app.visibility;
            app.exit_at = milliseconds();
            return .authenticated;
        }
        app.failed_until = milliseconds() + 1500;
        app.dirty = true;
        return .denied;
    }

    pub fn tick(app: *App) session.Timer {
        const now = milliseconds();
        var wait: i64 = 1000;
        inline for (.{ &app.failed_until, &app.clear_at }) |deadline| {
            if (deadline.* != 0) {
                if (deadline.* <= now) {
                    deadline.* = 0;
                    app.input.clear();
                    app.dirty = true;
                } else wait = @min(wait, deadline.* - now);
            }
        }
        var ts: linux.timespec = undefined;
        _ = linux.clock_gettime(.REALTIME, &ts);
        const minute = @divFloor(ts.sec, 60);
        if (minute != app.minute) {
            app.minute = minute;
            app.dirty = true;
        }
        if (app.exit_at) |began| {
            const progress = @min(1, @as(f64, @floatFromInt(now - began)) / exit_ms);
            app.visibility = app.exit_visibility * (1 - progress * progress);
            if (progress == 1) return .{ .timeout_ms = 1000, .redraw = false, .finish_unlock = true };
            wait = @min(wait, @min(33, began + exit_ms - now));
            app.dirty = true;
        } else if (app.entered_at) |began| {
            const remaining = @max(0, began + enter_ms - now);
            const fraction = @as(f64, @floatFromInt(remaining)) / enter_ms;
            app.visibility = 1 - (1 - enter_visibility) * fraction * fraction * fraction;
            if (remaining == 0) app.entered_at = null else wait = @min(wait, @min(33, remaining));
            app.dirty = true;
        }
        defer app.dirty = false;
        return .{ .timeout_ms = @intCast(wait), .redraw = app.dirty };
    }
};

fn start(init: std.process.Init.Minimal, daemon: bool) !void {
    const env = init.environ;
    var notify: ?c_int = null;
    if (daemon) {
        // Ensure even a launcher with closed stdio gets a readiness fd above 2.
        for (0..3) |i| {
            if (linux.errno(linux.fcntl(@intCast(i), linux.F.GETFD, 0)) == .BADF and
                linux.open("/dev/null", .{ .ACCMODE = .RDWR }, 0) != i) return error.NoDevNull;
        }
        var pair: [2]c_int = undefined;
        if (linux.socketpair(linux.AF.UNIX, linux.SOCK.SEQPACKET | linux.SOCK.CLOEXEC, 0, &pair) != 0) return error.Socket;
        const pid = linux.fork();
        if (linux.errno(pid) != .SUCCESS) return error.Fork;
        if (pid != 0) {
            _ = linux.close(pair[1]);
            var byte: [1]u8 = undefined;
            if (linux.read(pair[0], &byte, 1) != 1 or byte[0] != 'L') return error.NotLocked;
            return;
        }
        _ = linux.close(pair[0]);
        if (linux.errno(linux.setsid()) != .SUCCESS) return error.Detach;
        notify = pair[1];
        try auth.silence();
    }

    var worker = try auth.Worker.start();
    defer worker.deinit();
    var app: App = .{ .worker = &worker, .notify = notify, .input = .{ .secret = worker.secret } };
    defer app.input.reset();
    app.input.locale = env.getPosix("LC_ALL") orelse env.getPosix("LC_CTYPE") orelse env.getPosix("LANG") orelse "C";
    try session.run(env, &app);
}

pub fn main(init: std.process.Init.Minimal) u8 {
    const args = init.args.vector[1..];
    const daemon = args.len == 1 and (std.mem.eql(u8, std.mem.span(args[0]), "-f") or std.mem.eql(u8, std.mem.span(args[0]), "--daemonize"));
    if (args.len != 0 and !daemon) {
        std.debug.print("Usage: md-lock [-f|--daemonize]\n", .{});
        return if (std.mem.eql(u8, std.mem.span(args[0]), "--help")) 0 else 2;
    }
    start(init, daemon) catch |err| {
        std.log.err("md-lock: {t}", .{err});
        return 1;
    };
    return 0;
}
