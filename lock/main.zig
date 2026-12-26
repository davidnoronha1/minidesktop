//! Native single-seat ext-session-lock-v1 client for niri.
const std = @import("std");
const linux = std.os.linux;
const wayland = @import("wayland");
const socket = wayland.socket;
const wire = wayland.wire;
const auth = @import("auth.zig");
const Keyboard = @import("Keyboard.zig");
const draw = @import("draw.zig");
const alloc = std.heap.smp_allocator;

const Output = struct {
    name: u32,
    output: u32,
    surface: u32 = 0,
    role: u32 = 0,
    width: u32 = 0,
    height: u32 = 0,
    dirty: bool = false,
};

fn milliseconds() i64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return ts.sec * 1000 + @divTrunc(ts.nsec, 1_000_000);
}

const App = struct {
    fd: c_int,
    worker: c_int,
    notify: ?c_int,
    out: socket.ByteQueue = .{},
    out_fds: socket.FdQueue = .{},
    in_fds: socket.FdQueue = .{},
    next_id: u32 = 4,
    free_ids: std.ArrayList(u32) = .empty,
    outputs: std.ArrayList(Output) = .empty,
    compositor: u32 = 0,
    shm: u32 = 0,
    manager: u32 = 0,
    lock: u32 = 0,
    locked: bool = false,
    unlocking: u32 = 0,
    done: bool = false,
    seat: u32 = 0,
    seat_name: u32 = 0,
    keyboard: u32 = 0,
    input: Keyboard = .{},
    // A keymap descriptor can still arrive after wl_keyboard.release.
    retiring: std.ArrayList(u32) = .empty,
    checking: bool = false,
    failed_until: i64 = 0,
    clear_at: i64 = 0,
    minute: i64 = -1,

    const registry = 2;
    const announced = 3;

    fn newId(app: *App) u32 {
        if (app.free_ids.pop()) |id| return id;
        defer app.next_id += 1;
        return app.next_id;
    }

    fn send(app: *App, object: u32, opcode: u16, args: []const u32) !void {
        try wire.writeMessage(&app.out.buf, alloc, object, opcode, args);
    }

    fn bind(app: *App, name: u32, interface: []const u8, version: u32) !u32 {
        const id = app.newId();
        const out = &app.out.buf;
        const offset = try wire.beginMessage(out, alloc, registry, wire.wl_registry.req_bind);
        try wire.writeU32(out, alloc, name);
        try wire.writeString(out, alloc, interface);
        try wire.writeU32(out, alloc, version);
        try wire.writeU32(out, alloc, id);
        wire.endMessage(out, offset);
        return id;
    }

    fn addGlobal(app: *App, name: u32, interface: []const u8, version: u32) !void {
        const eq = std.mem.eql;
        if (eq(u8, interface, "wl_compositor") and version >= 4) {
            app.compositor = try app.bind(name, interface, 4);
        } else if (eq(u8, interface, "wl_shm")) {
            app.shm = try app.bind(name, interface, 1);
        } else if (eq(u8, interface, "ext_session_lock_manager_v1")) {
            app.manager = try app.bind(name, interface, 1);
        } else if (eq(u8, interface, "wl_seat") and app.seat == 0 and version >= 5) {
            app.seat = try app.bind(name, interface, 5);
            app.seat_name = name;
        } else if (eq(u8, interface, "wl_output")) {
            if (version < 3) return error.UnsupportedOutput;
            const output = try app.bind(name, interface, 3);
            const screen = try app.outputs.addOne(alloc);
            screen.* = .{ .name = name, .output = output };
            if (app.lock != 0) try app.createSurface(screen);
        }
    }

    fn createSurface(app: *App, screen: *Output) !void {
        screen.surface = app.newId();
        screen.role = app.newId();
        try app.send(app.compositor, wire.wl_compositor.req_create_surface, &.{screen.surface});
        try app.send(app.lock, 1, &.{ screen.role, screen.surface, screen.output }); // get_lock_surface
    }

    fn removeGlobal(app: *App, name: u32) !void {
        if (name == app.seat_name) {
            try app.dropKeyboard();
            try app.send(app.seat, 3, &.{}); // wl_seat.release
            app.seat = 0;
            app.seat_name = 0;
        }
        for (app.outputs.items, 0..) |screen, i| {
            if (screen.name != name) continue;
            if (screen.role != 0) {
                try app.send(screen.role, 0, &.{});
                try app.send(screen.surface, wire.wl_surface.req_destroy, &.{});
            }
            try app.send(screen.output, wire.wl_output.req_release, &.{});
            _ = app.outputs.swapRemove(i);
            break;
        }
    }

    fn dropKeyboard(app: *App) !void {
        if (app.keyboard == 0) return;
        try app.send(app.keyboard, 0, &.{}); // wl_keyboard.release
        try app.retiring.append(alloc, app.keyboard);
        app.keyboard = 0;
        app.input.reset();
        app.redraw();
    }

    fn redraw(app: *App) void {
        for (app.outputs.items) |*screen| screen.dirty = true;
    }

    fn status(app: *App) draw.Status {
        if (app.checking) return .checking;
        if (app.input.state == null) return .unavailable;
        if (app.failed_until != 0) return .failed;
        if (app.input.overflow) return .overflow;
        return if (app.input.length > 0) .typing else .idle;
    }

    fn render(app: *App, screen: *Output) !void {
        const w = screen.width;
        const h = screen.height;
        if (!screen.dirty or w == 0 or h == 0) return;
        const size = std.math.cast(u31, @as(u64, w) * h * 4) orelse return error.ScreenTooLarge;
        const fd = try std.posix.memfd_create("md-lock", linux.MFD.CLOEXEC);
        try app.out_fds.buf.append(alloc, fd);
        if (linux.ftruncate(fd, size) != 0) return error.OutOfMemory;
        const bytes = try std.posix.mmap(null, size, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0);
        defer std.posix.munmap(bytes);
        draw.paint(bytes, w, h, app.status(), app.input.caps);
        const pool = app.newId();
        const buffer = app.newId();
        try app.send(app.shm, wire.wl_shm.req_create_pool, &.{ pool, size });
        try app.send(pool, wire.wl_shm_pool.req_create_buffer, &.{ buffer, 0, w, h, w * 4, wire.wl_shm.format_xrgb8888 });
        try app.send(pool, wire.wl_shm_pool.req_destroy, &.{});
        try app.send(screen.surface, wire.wl_surface.req_attach, &.{ buffer, 0, 0 });
        try app.send(screen.surface, wire.wl_surface.req_damage_buffer, &.{ 0, 0, w, h });
        try app.send(screen.surface, wire.wl_surface.req_commit, &.{});
        // Never reuse this backing store. The server retains its own reference.
        try app.send(buffer, wire.wl_buffer.req_destroy, &.{});
        screen.dirty = false;
    }

    fn keyboardEvent(app: *App, opcode: u16, args: *wire.Reader) !void {
        const before = app.status();
        const caps = app.input.caps;
        switch (opcode) {
            0 => {
                if (app.in_fds.len() == 0) return error.MissingKeymap;
                const fd = app.in_fds.slice()[0];
                app.in_fds.consume(1);
                // Keep rendering while awaiting a replacement keymap or keyboard.
                app.input.keymap(fd, try args.readU32(), try args.readU32()) catch |err| {
                    std.log.err("keyboard unavailable: {t}", .{err});
                };
            },
            wire.wl_keyboard.ev_leave => app.input.clear(),
            3 => {
                _ = try args.readU32(); // serial
                _ = try args.readU32(); // time
                const key = try args.readU32();
                if (try args.readU32() != 1 or !app.locked or app.checking or app.failed_until != 0) return;
                switch (app.input.press(key)) {
                    .none => return,
                    .edit => app.clear_at = milliseconds() + 15000,
                    .submit => {
                        defer app.input.clear();
                        try auth.packet(app.worker, &auth.secret);
                        app.clear_at = 0;
                        app.checking = true;
                    },
                }
            },
            4 => {
                _ = try args.readU32();
                app.input.modifiers(try args.readU32(), try args.readU32(), try args.readU32(), try args.readU32());
            },
            else => {},
        }
        if (before != app.status() or caps != app.input.caps) app.redraw();
    }

    fn handle(app: *App, message: wire.Message) !void {
        const id = message.header.object_id;
        const op = message.header.opcode;
        var args: wire.Reader = try .init(message.bytes);
        if (id == 1 and op == wire.wl_display.ev_error) return error.Protocol;
        if (app.unlocking != 0) {
            if (id == app.unlocking) app.done = true;
            return;
        }
        if (id == 1 and op == wire.wl_display.ev_delete_id) {
            const freed = try args.readU32();
            if (std.mem.findScalar(u32, app.retiring.items, freed)) |i| _ = app.retiring.swapRemove(i);
            if (freed > announced) try app.free_ids.append(alloc, freed);
        } else if (id == registry) {
            const name = try args.readU32();
            if (op == wire.wl_registry.ev_global) {
                const interface = try args.readString() orelse return error.MalformedMessage;
                try app.addGlobal(name, interface, try args.readU32());
            } else if (op == wire.wl_registry.ev_global_remove) try app.removeGlobal(name);
        } else if (id == announced and app.lock == 0) {
            if (app.manager == 0 or app.compositor == 0 or app.shm == 0 or app.seat == 0) return error.UnsupportedCompositor;
            app.lock = app.newId();
            try app.send(app.manager, 1, &.{app.lock}); // lock
            for (app.outputs.items) |*screen| try app.createSurface(screen);
        } else if (id == app.lock) {
            if (op != 0 or app.locked) return error.LockFinished;
            std.log.debug("compositor confirmed session lock", .{});
            app.locked = true;
            if (app.notify) |fd| {
                auth.packet(fd, "L") catch {};
                _ = linux.close(fd);
                app.notify = null;
            }
        } else if (id == app.seat and op == 0) {
            const capabilities = try args.readU32();
            if (capabilities & 2 == 0) {
                try app.dropKeyboard();
            } else if (app.keyboard == 0) {
                app.keyboard = app.newId();
                try app.send(app.seat, wire.wl_seat.req_get_keyboard, &.{app.keyboard});
            }
        } else if (id == app.keyboard) {
            try app.keyboardEvent(op, &args);
        } else if (op == 0 and std.mem.findScalar(u32, app.retiring.items, id) != null) {
            if (app.in_fds.len() == 0) return error.MissingKeymap;
            _ = linux.close(app.in_fds.slice()[0]);
            app.in_fds.consume(1);
        } else for (app.outputs.items) |*screen| {
            if (id != screen.role or op != 0) continue;
            try app.send(id, 1, &.{try args.readU32()}); // ack_configure
            screen.width = try args.readU32();
            screen.height = try args.readU32();
            screen.dirty = true;
            break;
        }
    }

    fn result(app: *App) !void {
        const reply = try auth.reply(app.worker);
        if (!app.locked or !app.checking) return error.UnexpectedReply;
        app.checking = false;
        switch (reply) {
            'Y' => {
                // The only unlock path. Wait for a round trip before disconnecting.
                try app.send(app.lock, 2, &.{});
                app.unlocking = app.newId();
                try app.send(1, wire.wl_display.req_sync, &.{app.unlocking});
            },
            'N' => {
                app.failed_until = milliseconds() + 1500;
                app.redraw();
            },
            else => return error.UnexpectedReply,
        }
    }

    fn tick(app: *App) i32 {
        const now = milliseconds();
        var wait: i64 = 1000;
        inline for (.{ &app.failed_until, &app.clear_at }) |deadline| {
            if (deadline.* != 0) {
                if (deadline.* <= now) {
                    deadline.* = 0;
                    app.input.clear();
                    app.redraw();
                } else wait = @min(wait, deadline.* - now);
            }
        }
        var ts: linux.timespec = undefined;
        _ = linux.clock_gettime(.REALTIME, &ts);
        const minute = @divFloor(ts.sec, 60);
        if (minute != app.minute) {
            app.minute = minute;
            app.redraw();
        }
        return @intCast(wait);
    }

    fn run(app: *App) !void {
        try app.send(1, wire.wl_display.req_get_registry, &.{registry});
        try app.send(1, wire.wl_display.req_sync, &.{announced});
        var in: [65536]u8 = undefined;
        var len: usize = 0;
        while (!app.done) {
            const timeout = app.tick();
            if (app.unlocking == 0) for (app.outputs.items) |*screen| try app.render(screen);
            if (socket.flush(app.fd, &app.out, &app.out_fds) != null) return error.Disconnected;
            var poll = [_]linux.pollfd{
                .{ .fd = app.fd, .events = linux.POLL.IN, .revents = 0 },
                .{ .fd = if (app.unlocking == 0) app.worker else -1, .events = linux.POLL.IN, .revents = 0 },
            };
            if (app.out.len() != 0) poll[0].events |= linux.POLL.OUT;
            switch (linux.errno(linux.poll(&poll, poll.len, timeout))) {
                .SUCCESS => {},
                .INTR => continue,
                else => return error.Poll,
            }
            if (poll[0].revents != 0) {
                var fds: [socket.max_recv_fds]c_int = undefined;
                switch (socket.recvWithFds(app.fd, in[len..], &fds)) {
                    .data => |data| {
                        len += data.nbytes;
                        try app.in_fds.buf.appendSlice(alloc, fds[0..data.nfds]);
                    },
                    .would_block => {},
                    else => return error.Disconnected,
                }
                var messages: wire.Messages = .{ .buf = in[0..len] };
                while (try messages.next()) |message| try app.handle(message);
                std.mem.copyForwards(u8, &in, in[messages.pos..len]);
                len -= messages.pos;
            }
            if (poll[1].revents != 0) try app.result();
        }
    }
};

fn start(init: std.process.Init.Minimal, daemon: bool) !void {
    const env = init.environ;
    const inherited = if (env.getPosix("WAYLAND_SOCKET")) |value| try std.fmt.parseInt(c_int, value, 10) else null;
    if (inherited) |fd| {
        if (fd < 3 or linux.errno(linux.fcntl(fd, linux.F.GETFD, 0)) != .SUCCESS) return error.InvalidSocket;
    }
    var notify: ?c_int = null;
    if (daemon) {
        // Ensure even a launcher with closed stdio gets a readiness fd above 2.
        for (0..3) |i| {
            if (linux.errno(linux.fcntl(@intCast(i), linux.F.GETFD, 0)) == .BADF and
                linux.open("/dev/null", .{ .ACCMODE = .RDWR }, 0) != i) return error.NoDevNull;
        }
        const pair = try auth.pair();
        const pid = linux.fork();
        if (linux.errno(pid) != .SUCCESS) return error.Fork;
        if (pid != 0) {
            _ = linux.close(pair[1]);
            if (try auth.reply(pair[0]) != 'L') return error.NotLocked;
            return;
        }
        _ = linux.close(pair[0]);
        if (linux.errno(linux.setsid()) != .SUCCESS) return error.Detach;
        notify = pair[1];
        try auth.silence();
    }
    const worker = try auth.start();
    defer auth.clear();
    var buf: [socket.max_un_path]u8 = undefined;
    const path = try socket.displayPath(&buf, env.getPosix("XDG_RUNTIME_DIR") orelse "", env.getPosix("WAYLAND_DISPLAY") orelse "wayland-0");
    const fd = inherited orelse try socket.connect(path);
    var app: App = .{ .fd = fd, .worker = worker, .notify = notify };
    app.input.locale = env.getPosix("LC_ALL") orelse env.getPosix("LC_CTYPE") orelse env.getPosix("LANG") orelse "C";
    try app.run();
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
