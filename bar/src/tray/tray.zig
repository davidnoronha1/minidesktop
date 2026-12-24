//! The system tray: StatusNotifierItem icons and their menus, over the session D-Bus. Without a
//! session bus it stays empty.

const std = @import("std");
const Allocator = std.mem.Allocator;
const wake = @import("sysinfo").wake;
const dbus = @import("dbus.zig");
const host = @import("host.zig");
const Icons = @import("../icons.zig").Icons;
const c = dbus.c;

pub const Kind = host.Kind;
pub const Command = host.Command;

/// Talks to the bus on a thread of its own, because applications can be slow to answer.
pub const Tray = struct {
    allocator: Allocator,
    io: std.Io,
    icons: *const Icons,
    /// Called from the thread.
    on_change: *const fn (ctx: ?*anyopaque) void,
    ctx: ?*anyopaque,

    wake: wake.Wake,
    thread: std.Thread = undefined,
    stopping: std.atomic.Value(bool) = .init(false),

    /// Guards the fields below.
    mutex: std.Io.Mutex = .init,
    /// The items as JSON; empty before the first ones.
    json: []const u8 = "",
    /// They own their strings.
    commands: std.ArrayList(Command) = .empty,

    pub fn create(allocator: Allocator, io: std.Io, icons: *const Icons, on_change: *const fn (ctx: ?*anyopaque) void, ctx: ?*anyopaque) !*Tray {
        const pipe: wake.Wake = try .init();
        errdefer pipe.deinit();
        const self = try allocator.create(Tray);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .io = io, .icons = icons, .on_change = on_change, .ctx = ctx, .wake = pipe };
        self.thread = try std.Thread.spawn(.{}, run, .{self});
        return self;
    }

    pub fn destroy(self: *Tray) void {
        self.stopping.store(true, .release);
        self.wake.signal();
        self.thread.join();

        self.allocator.free(self.json);
        freeCommands(self.allocator, &self.commands);
        self.wake.deinit();
        self.allocator.destroy(self);
    }

    pub fn writeJson(self: *Tray, s: *std.json.Stringify) !void {
        self.mutex.lock(self.io) catch return;
        defer self.mutex.unlock(self.io);
        try s.beginWriteRaw();
        try s.writer.writeAll(if (self.json.len > 0) self.json else "[]");
        s.endWriteRaw();
    }

    /// Have the thread carry out `command`, whose strings are copied.
    pub fn send(self: *Tray, command: Command) void {
        self.queue(command) catch return;
        self.wake.signal();
    }

    fn queue(self: *Tray, command: Command) !void {
        var owned = command;
        owned.id = try self.allocator.dupe(u8, command.id);
        errdefer self.allocator.free(owned.id);
        owned.path = try self.allocator.dupe(u8, command.path);
        errdefer self.allocator.free(owned.path);
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        try self.commands.append(self.allocator, owned);
    }

    fn publish(self: *Tray, h: *host.Host) !void {
        var out: std.Io.Writer.Allocating = .init(self.allocator);
        defer out.deinit();
        var s: std.json.Stringify = .{ .writer = &out.writer };
        try h.writeJson(&s);
        const json = try out.toOwnedSlice();
        {
            errdefer self.allocator.free(json);
            try self.mutex.lock(self.io);
            defer self.mutex.unlock(self.io);
            self.allocator.free(self.json);
            self.json = json;
        }
        self.on_change(self.ctx);
    }
};

fn freeCommands(allocator: Allocator, commands: *std.ArrayList(Command)) void {
    for (commands.items) |command| {
        allocator.free(command.id);
        allocator.free(command.path);
    }
    commands.deinit(allocator);
}

fn run(self: *Tray) void {
    const conn = c.dbus_bus_get_private(c.DBUS_BUS_SESSION, null) orelse return;
    defer {
        c.dbus_connection_close(conn);
        c.dbus_connection_unref(conn);
    }
    c.dbus_connection_set_exit_on_disconnect(conn, 0);
    var socket: c_int = -1;
    if (c.dbus_connection_get_unix_fd(conn, &socket) == 0) return;

    var h = host.Host.init(self.allocator, self.icons, conn) catch return;
    defer h.deinit();

    while (!self.stopping.load(.acquire)) {
        self.mutex.lock(self.io) catch return;
        var commands = self.commands;
        self.commands = .empty;
        self.mutex.unlock(self.io);
        for (commands.items) |command| h.run(command);
        freeCommands(self.allocator, &commands);

        _ = c.dbus_connection_read_write(conn, 0);
        while (c.dbus_connection_pop_message(conn)) |msg| {
            h.handleMessage(msg);
            c.dbus_message_unref(msg);
        }

        h.refresh();
        if (h.changed) {
            h.changed = false;
            self.publish(&h) catch {};
        }

        c.dbus_connection_flush(conn);
        if (c.dbus_connection_get_is_connected(conn) == 0) return;

        // Waiting for a reply may have queued signals already, which the socket doesn't report again.
        const timeout_ms: c_int = if (c.dbus_connection_get_dispatch_status(conn) == c.DBUS_DISPATCH_DATA_REMAINS)
            0
        else if (c.dbus_connection_has_messages_to_send(conn) != 0) 10 else -1;
        var fds = [_]std.posix.pollfd{ self.wake.pollfd(), wake.readable(socket) };
        _ = std.c.poll(&fds, fds.len, timeout_ms);
        self.wake.clear();
    }
}

extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;

test "without a session bus the tray stays empty" {
    const alloc = std.testing.allocator;
    _ = setenv("DBUS_SESSION_BUS_ADDRESS", "unix:path=/nonexistent", 1);
    const ignore = struct {
        fn change(_: ?*anyopaque) void {}
    }.change;
    const tray: *Tray = try .create(alloc, std.testing.io, undefined, ignore, null);
    defer tray.destroy();
    tray.send(.{ .kind = .activate, .id = ":1.1" });

    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    var s: std.json.Stringify = .{ .writer = &out.writer };
    try tray.writeJson(&s);
    try std.testing.expectEqualStrings("[]", out.written());
}
