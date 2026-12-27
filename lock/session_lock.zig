//! Single-seat ext-session-lock-v1 driver for md-lock. Only the local
//! authentication worker can approve an unlock.
const std = @import("std");
const linux = std.os.linux;
const wayland = @import("wayland");
const wire = wayland.wire;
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

pub const KeyboardEvent = union(enum) {
    // The keymap descriptor is borrowed for the duration of the callback.
    keymap: struct { fd: c_int, format: u32, size: u32 },
    modifiers: struct { depressed: u32, latched: u32, locked: u32, group: u32 },
    leave,
    removed,
    press: u32,
};

pub const Timer = struct { timeout_ms: i32, redraw: bool, finish_unlock: bool = false };
pub const Decision = enum { denied, authenticated };

/// Takes ownership of the Wayland connection. Host supplies locked(), paint(),
/// keyboard(), tick(), authFd() and authenticate(). See lock/main.zig.
pub fn run(env: std.process.Environ, host: anytype) !void {
    const inherited = if (env.getPosix("WAYLAND_SOCKET")) |value| try std.fmt.parseInt(c_int, value, 10) else null;
    if (inherited) |fd| {
        if (fd < 3 or linux.errno(linux.fcntl(fd, linux.F.GETFD, 0)) != .SUCCESS) return error.InvalidSocket;
    }
    const client = if (inherited) |fd| try wayland.Client.init(alloc, fd) else try wayland.Client.connect(alloc, env.getPosix("XDG_RUNTIME_DIR") orelse "", env.getPosix("WAYLAND_DISPLAY") orelse "wayland-0");
    var app: Session(@TypeOf(host)) = .{ .client = client, .host = host };
    defer app.deinit();
    try app.loop();
}

fn Session(comptime Host: type) type {
    return struct {
        const App = @This();
        host: Host,
        client: wayland.Client,
        outputs: std.ArrayList(Output) = .empty,
        compositor: u32 = 0,
        shm: u32 = 0,
        manager: u32 = 0,
        lock: u32 = 0,
        locked: bool = false,
        authenticated: bool = false,
        unlocking: u32 = 0,
        done: bool = false,
        seat: u32 = 0,
        seat_name: u32 = 0,
        keyboard: u32 = 0,
        // A keymap descriptor can still arrive after wl_keyboard.release.
        retiring: std.ArrayList(u32) = .empty,

        fn deinit(app: *App) void {
            app.client.deinit();
            app.outputs.deinit(alloc);
            app.retiring.deinit(alloc);
        }
        const registry = wayland.Client.registry;
        const announced = wayland.Client.announced;

        fn newId(app: *App) u32 {
            const id = app.client.newId();
            // The compositor has let go of it, so no more keymaps come for it.
            if (std.mem.findScalar(u32, app.retiring.items, id)) |i| _ = app.retiring.swapRemove(i);
            return id;
        }

        fn send(app: *App, object: u32, opcode: u16, args: []const u32) !void {
            try app.client.send(object, opcode, args);
        }

        fn bind(app: *App, name: u32, interface: []const u8, version: u32) !u32 {
            return app.client.bind(name, interface, version);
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
            try app.host.keyboard(.removed);
            app.redraw();
        }

        fn redraw(app: *App) void {
            for (app.outputs.items) |*screen| screen.dirty = true;
        }

        fn render(app: *App, screen: *Output) !void {
            const w = screen.width;
            const h = screen.height;
            if (!screen.dirty or w == 0 or h == 0) return;
            const size = std.math.cast(u31, @as(u64, w) * h * 4) orelse return error.ScreenTooLarge;
            const fd = try std.posix.memfd_create("md-lock", linux.MFD.CLOEXEC);
            defer _ = linux.close(fd);
            if (linux.ftruncate(fd, size) != 0) return error.OutOfMemory;
            const bytes = try std.posix.mmap(null, size, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0);
            defer std.posix.munmap(bytes);
            app.host.paint(bytes, w, h);
            const pool = app.newId();
            const buffer = app.newId();
            try app.client.sendFd(fd);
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
            const event: KeyboardEvent = switch (opcode) {
                0 => {
                    const fd = try app.client.takeFd();
                    defer _ = linux.close(fd);
                    try app.host.keyboard(.{ .keymap = .{ .fd = fd, .format = try args.readU32(), .size = try args.readU32() } });
                    return;
                },
                wire.wl_keyboard.ev_leave => .leave,
                3 => press: {
                    _ = try args.readU32(); // serial
                    _ = try args.readU32(); // time
                    const key = try args.readU32();
                    if (try args.readU32() != 1 or !app.locked or app.authenticated) return;
                    break :press .{ .press = key };
                },
                4 => mods: {
                    _ = try args.readU32();
                    break :mods .{ .modifiers = .{ .depressed = try args.readU32(), .latched = try args.readU32(), .locked = try args.readU32(), .group = try args.readU32() } };
                },
                else => return,
            };
            try app.host.keyboard(event);
        }

        fn handle(app: *App, message: wire.Message) !void {
            const id = message.header.object_id;
            const op = message.header.opcode;
            var args: wire.Reader = try .init(message.bytes);
            if (app.unlocking != 0) {
                if (id == app.unlocking) app.done = true;
                return;
            }
            if (id == registry) {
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
                app.host.locked();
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
                _ = linux.close(try app.client.takeFd());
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
            if (!app.locked) return error.UnexpectedReply;
            app.authenticated = try app.host.authenticate() == .authenticated;
        }

        fn unlock(app: *App) !void {
            // The only unlock path. Wait for a round trip before disconnecting.
            try app.send(app.lock, 2, &.{});
            app.unlocking = app.newId();
            try app.send(1, wire.wl_display.req_sync, &.{app.unlocking});
        }

        fn loop(app: *App) !void {
            while (!app.done) {
                const timer = app.host.tick();
                if (timer.redraw) app.redraw();
                if (timer.finish_unlock and app.authenticated and app.unlocking == 0) try app.unlock();
                if (app.unlocking == 0 and app.client.out.len() == 0) for (app.outputs.items) |*screen| try app.render(screen);
                var poll = [_]linux.pollfd{
                    .{ .fd = app.client.fd, .events = app.client.flush(), .revents = 0 },
                    .{ .fd = if (!app.authenticated) app.host.authFd() else -1, .events = linux.POLL.IN, .revents = 0 },
                };
                switch (linux.errno(linux.poll(&poll, poll.len, timer.timeout_ms))) {
                    .SUCCESS => {},
                    .INTR => continue,
                    else => return error.Poll,
                }
                if (poll[0].revents != 0) {
                    try app.client.receive();
                    while (try app.client.next()) |message| try app.handle(message);
                }
                if (poll[1].revents != 0) try app.result();
            }
        }
    };
}
