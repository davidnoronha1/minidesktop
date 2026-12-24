//! The system tray: StatusNotifierItem icons and their menus, over the session D-Bus. Without a
//! session bus it stays empty.

const std = @import("std");
const Allocator = std.mem.Allocator;
const aerogel = @import("aerogel");
const os = @import("sysinfo").os;
const dbus = @import("dbus");
const host = @import("host.zig");
const Icons = @import("../icons.zig").Icons;
const c = dbus.c;

pub const Kind = host.Kind;
pub const Command = host.Command;

/// Called on the loop with the items as JSON, which is only valid during the call.
pub const Listener = struct {
    ctx: ?*anyopaque,
    on_change: *const fn (ctx: ?*anyopaque, json: []const u8) void,
};

pub const Tray = struct {
    allocator: Allocator,
    loop: *aerogel.Tasks,
    icons: *const Icons,
    listener: Listener,
    bus: ?Bus = null,
    /// When to run without being woken. At first, at once.
    at: ?i64 = 0,

    const Bus = struct { conn: dbus.Connection, socket: c_int, host: host.Host };

    /// `loop` should be a worker: applications can be slow to answer.
    pub fn create(allocator: Allocator, loop: *aerogel.Tasks, icons: *const Icons, listener: Listener) !*Tray {
        const self = try allocator.create(Tray);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .loop = loop, .icons = icons, .listener = listener };
        try loop.add(.init(self));
        return self;
    }

    pub fn destroy(self: *Tray) void {
        self.loop.remove(self);
        self.disconnect();
        self.allocator.destroy(self);
    }

    /// Carry out `command`, soon.
    pub fn send(self: *Tray, command: Command) void {
        self.loop.postWith(self, run, command) catch {};
    }

    fn run(self: *Tray, command: Command) void {
        if (self.bus) |*bus| bus.host.run(command) else return;
        self.serve();
    }

    pub fn pollfds(self: *const Tray) [1]std.posix.pollfd {
        return .{os.readable(if (self.bus) |bus| bus.socket else -1)};
    }

    pub fn deadline(self: *const Tray) ?i64 {
        return self.at;
    }

    pub fn step(self: *Tray, fds: []const std.posix.pollfd, now: i64) void {
        const due = if (self.at) |at| now >= at else false;
        if (!due and fds[0].revents == 0) return;
        if (self.bus == null) self.connect() catch {
            self.at = null;
            return;
        };
        self.serve();
    }

    fn connect(self: *Tray) !void {
        const conn = c.dbus_bus_get_private(c.DBUS_BUS_SESSION, null) orelse return error.NoBus;
        errdefer {
            c.dbus_connection_close(conn);
            c.dbus_connection_unref(conn);
        }
        c.dbus_connection_set_exit_on_disconnect(conn, 0);
        var socket: c_int = -1;
        if (c.dbus_connection_get_unix_fd(conn, &socket) == 0) return error.NoSocket;
        self.bus = .{ .conn = conn, .socket = socket, .host = try .init(self.allocator, self.icons, conn) };
    }

    fn disconnect(self: *Tray) void {
        const bus = if (self.bus) |*bus| bus else return;
        bus.host.deinit();
        c.dbus_connection_close(bus.conn);
        c.dbus_connection_unref(bus.conn);
        self.bus = null;
    }

    /// Take in what has arrived, and send what is waiting.
    fn serve(self: *Tray) void {
        const bus = &self.bus.?;
        self.at = null;
        _ = c.dbus_connection_read_write(bus.conn, 0);
        while (c.dbus_connection_pop_message(bus.conn)) |msg| {
            bus.host.handleMessage(msg);
            c.dbus_message_unref(msg);
        }

        bus.host.refresh();
        if (bus.host.changed) {
            bus.host.changed = false;
            self.publish(&bus.host) catch {};
        }

        c.dbus_connection_flush(bus.conn);
        if (c.dbus_connection_get_is_connected(bus.conn) == 0) return self.disconnect();

        // Waiting for a reply may have queued signals already, which the socket doesn't report again.
        if (c.dbus_connection_get_dispatch_status(bus.conn) == c.DBUS_DISPATCH_DATA_REMAINS) {
            self.at = 0;
        } else if (c.dbus_connection_has_messages_to_send(bus.conn) != 0) {
            self.at = self.loop.now() + 10;
        }
    }

    fn publish(self: *Tray, h: *host.Host) !void {
        var out: std.Io.Writer.Allocating = .init(self.allocator);
        defer out.deinit();
        var s: std.json.Stringify = .{ .writer = &out.writer };
        try h.writeJson(&s);
        self.listener.on_change(self.listener.ctx, out.written());
    }
};

extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;

test "without a session bus the tray stays empty" {
    const alloc = std.testing.allocator;
    _ = setenv("DBUS_SESSION_BUS_ADDRESS", "unix:path=/nonexistent", 1);
    const never = struct {
        fn change(_: ?*anyopaque, _: []const u8) void {
            @panic("the tray has something");
        }
    }.change;
    var loop: aerogel.Tasks = try .init(alloc, std.testing.io);
    defer loop.deinit();
    const tray: *Tray = try .create(alloc, &loop, undefined, .{ .ctx = null, .on_change = never });
    defer tray.destroy();
    try loop.start();
    tray.send(.{ .kind = .activate, .id = ":1.1" });
    try std.Io.sleep(std.testing.io, .fromMilliseconds(50), .awake);
    try std.testing.expectEqual(null, tray.at);
}
