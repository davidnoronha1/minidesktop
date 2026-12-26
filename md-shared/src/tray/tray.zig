//! The system tray as an aerogel capability: StatusNotifierItem icons and their menus, over the
//! session D-Bus. Without a session bus it stays empty.

const std = @import("std");
const aerogel = @import("aerogel");
const dbus = @import("dbus");
pub const Host = @import("host.zig").Host;
const c = dbus.c;

/// Channel: `items`.
pub const Tray = struct {
    icons: *const aerogel.utils.icons.Icons,
    host: aerogel.CapabilityHost = undefined,
    /// A worker, because applications can be slow to answer.
    loop: *aerogel.Tasks = undefined,
    bus: ?Bus = null,
    /// When to run without being woken. At first, at once.
    at: ?i64 = 0,

    const Bus = struct { conn: dbus.Connection, socket: c_int, host: Host };

    pub const Command = @import("host.zig").Command;

    pub fn start(self: *Tray, host: aerogel.CapabilityHost) !void {
        self.host = host;
        self.loop = try host.loop.worker();
        try self.loop.add(.init(self));
    }

    pub fn stop(self: *Tray) void {
        self.loop.remove(self);
        self.disconnect();
    }

    /// Carry out `command`, soon.
    pub fn run(self: *Tray, command: Command) !void {
        switch (command) {
            inline else => |input, name| {
                // One command at a time: `postWith` copies the strings of a struct, not of a union.
                const Posted = struct {
                    fn run(tray: *Tray, copy: @TypeOf(input)) void {
                        const bus = if (tray.bus) |*bus| bus else return;
                        bus.host.run(@unionInit(Command, @tagName(name), copy));
                        tray.serve();
                    }
                };
                try self.loop.postWith(self, Posted.run, input);
            },
        }
    }

    pub fn pollfds(self: *const Tray) [1]std.posix.pollfd {
        return .{.{ .fd = if (self.bus) |bus| bus.socket else -1, .events = std.posix.POLL.IN, .revents = 0 }};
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
        self.bus = .{ .conn = conn, .socket = socket, .host = try .init(self.host.allocator, self.icons, conn) };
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
            self.host.publish("items", &bus.host);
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
};
pub const item = @import("item.zig");
pub const menu = @import("menu.zig");
pub const watcher = @import("watcher.zig");
pub const icon = @import("icon.zig");
