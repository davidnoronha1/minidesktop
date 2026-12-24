//! Bluetooth against a stand-in for BlueZ on a real bus. Run it with `zig build test`, which
//! starts a private bus for it.

const std = @import("std");
const dbus = @import("dbus");
const sysinfo = @import("sysinfo");
const open = @import("test_bus.zig").open;
const close = @import("test_bus.zig").close;
const property = @import("test_bus.zig").property;
const Watcher = sysinfo.bluetooth.Watcher;
const c = dbus.c;
const alloc = std.testing.allocator;

const adapter_path = "/org/bluez/hci0";
const mouse_path = adapter_path ++ "/dev_AA_AA_AA_AA_AA_AA";
const mouse = "AA:AA:AA:AA:AA:AA".*;

const Bluez = struct {
    conn: dbus.Connection,
    /// The methods called, except for reading the objects.
    calls: std.ArrayList(u8) = .empty,
    refuse: bool = false,
    connected: bool = false,
    /// A call to Pair that has not been answered yet.
    pairing: ?dbus.Message = null,
    /// Serials of what the agent is asked about the right device, and about another.
    asked: [2]u32 = @splat(0),
    allowed: [2]?bool = @splat(null),

    fn start() !Bluez {
        const conn = c.dbus_bus_get_private(c.DBUS_BUS_SYSTEM, null) orelse return error.NoBus;
        c.dbus_connection_set_exit_on_disconnect(conn, 0);
        _ = c.dbus_bus_request_name(conn, "org.bluez", 0, null);
        return .{ .conn = conn };
    }

    fn leave(self: *Bluez) void {
        self.calls.deinit(alloc);
        c.dbus_connection_close(self.conn);
        c.dbus_connection_unref(self.conn);
    }

    fn serve(self: *Bluez) !void {
        _ = c.dbus_connection_read_write(self.conn, 1);
        while (c.dbus_connection_pop_message(self.conn)) |msg| {
            defer c.dbus_message_unref(msg);
            switch (c.dbus_message_get_type(msg)) {
                c.DBUS_MESSAGE_TYPE_METHOD_CALL => try self.answer(msg),
                c.DBUS_MESSAGE_TYPE_METHOD_RETURN, c.DBUS_MESSAGE_TYPE_ERROR => self.agentAnswered(msg),
                else => {},
            }
        }
    }

    fn answer(self: *Bluez, msg: dbus.Message) !void {
        const member = std.mem.span(c.dbus_message_get_member(msg));
        const reply = c.dbus_message_new_method_return(msg).?;
        if (std.mem.eql(u8, member, "GetManagedObjects")) {
            self.writeObjects(reply);
            return dbus.send(self.conn, reply);
        }
        try self.calls.print(alloc, "{s} ", .{member});
        if (std.mem.eql(u8, member, "Pair")) {
            c.dbus_message_unref(reply);
            self.pairing = c.dbus_message_ref(msg);
            const agent: dbus.Address = .{ .dest = std.mem.span(c.dbus_message_get_sender(msg)), .path = "/org/minidesktop/agent" };
            for ([_][:0]const u8{ mouse_path, adapter_path ++ "/dev_BB_BB_BB_BB_BB_BB" }, &self.asked) |device, *serial| {
                serial.* = dbus.start(self.conn, agent, "org.bluez.Agent1", "RequestAuthorization", .{.{ .path = device }});
            }
            return;
        }
        if (self.refuse) {
            c.dbus_message_unref(reply);
            return dbus.send(self.conn, c.dbus_message_new_error(msg, "org.bluez.Error.Failed", "no").?);
        }
        if (std.mem.eql(u8, member, "Connect")) {
            self.connected = true;
            dbus.send(self.conn, c.dbus_message_new_signal(mouse_path, "org.freedesktop.DBus.Properties", "PropertiesChanged").?);
        }
        dbus.send(self.conn, reply);
    }

    fn agentAnswered(self: *Bluez, msg: dbus.Message) void {
        const serial = c.dbus_message_get_reply_serial(msg);
        for (self.asked, &self.allowed) |asked, *allowed| {
            if (serial == asked) allowed.* = c.dbus_message_get_type(msg) == c.DBUS_MESSAGE_TYPE_METHOD_RETURN;
        }
        if (self.allowed[0] == null or self.allowed[1] == null) return;
        const pair = self.pairing orelse return;
        defer c.dbus_message_unref(pair);
        self.pairing = null;
        dbus.send(self.conn, c.dbus_message_new_method_return(pair).?);
    }

    fn writeObjects(self: *Bluez, reply: dbus.Message) void {
        var out: c.DBusMessageIter = .{};
        c.dbus_message_iter_init_append(reply, &out);
        const objects = open(&out, c.DBUS_TYPE_ARRAY, "{oa{sa{sv}}}");
        object(objects, adapter_path, "org.bluez.Adapter1", .{ .Powered = true, .Discovering = false }, null);
        object(objects, mouse_path, "org.bluez.Device1", .{
            .Address = &mouse,
            .Name = "MX",
            .Alias = "Mouse",
            .Paired = false,
            .Connected = self.connected,
        }, null);
        object(objects, adapter_path ++ "/dev_BB_BB_BB_BB_BB_BB", "org.bluez.Device1", .{
            .Address = "BB:BB:BB:BB:BB:BB",
            .Name = "Buds",
            .Alias = "Buds",
            .Paired = true,
            .Connected = true,
        }, 70);
        object(objects, adapter_path ++ "/dev_CC_CC_CC_CC_CC_CC", "org.bluez.Device1", .{
            .Address = "CC:CC:CC:CC:CC:CC",
            .Alias = "CC-CC-CC-CC-CC-CC",
            .Paired = false,
        }, null);
        close(&out, objects);
    }

    fn object(objects: *c.DBusMessageIter, path: [:0]const u8, interface: [:0]const u8, properties: anytype, battery: ?u8) void {
        const entry = open(objects, c.DBUS_TYPE_DICT_ENTRY, null);
        dbus.write(entry, .{ .path = path });
        const interfaces = open(entry, c.DBUS_TYPE_ARRAY, "{sa{sv}}");
        if (battery) |percent| interfaceEntry(interfaces, "org.bluez.Battery1", .{ .Percentage = percent });
        interfaceEntry(interfaces, interface, properties);
        close(entry, interfaces);
        close(objects, entry);
    }

    fn interfaceEntry(interfaces: *c.DBusMessageIter, name: [:0]const u8, properties: anytype) void {
        const entry = open(interfaces, c.DBUS_TYPE_DICT_ENTRY, null);
        dbus.write(entry, name);
        const dict = open(entry, c.DBUS_TYPE_ARRAY, "{sv}");
        inline for (@typeInfo(@TypeOf(properties)).@"struct".field_names) |field| property(dict, field, @field(properties, field));
        close(entry, dict);
        close(interfaces, entry);
    }
};

/// The last event, as JSON.
const Seen = struct {
    json: std.ArrayList(u8) = .empty,

    fn onEvent(ctx: ?*anyopaque, event: sysinfo.Event) void {
        const self: *Seen = @ptrCast(@alignCast(ctx.?));
        self.json.clearRetainingCapacity();
        self.json.print(alloc, "{f}", .{std.json.fmt(event.bluetooth, .{})}) catch @panic("OOM");
    }
};

/// Run both sides until the last event has `text` in it.
fn waitFor(watcher: *Watcher, bluez: ?*Bluez, seen: *Seen, text: []const u8) !void {
    for (0..2000) |_| {
        if (std.mem.indexOf(u8, seen.json.items, text) != null) return;
        if (bluez) |b| try b.serve();
        var fds = watcher.pollfds();
        _ = std.c.poll(&fds, fds.len, 1);
        watcher.step(&fds, sysinfo.wake.milliseconds(std.testing.io));
    }
    std.debug.print("waited for {s}\nthe last event is {s}\n", .{ text, seen.json.items });
    return error.Timeout;
}

test "devices are listed, paired and connected, and go away with BlueZ" {
    var seen: Seen = .{};
    defer seen.json.deinit(alloc);
    var watcher: Watcher = .init(alloc, std.testing.io, .{ .ctx = &seen, .on_event = Seen.onEvent });
    defer watcher.deinit();
    try waitFor(&watcher, null, &seen, "null");

    var bluez: Bluez = try .start();
    var running = true;
    defer if (running) bluez.leave();
    try waitFor(&watcher, &bluez, &seen, "\"powered\":true");
    // Connected first, and without the one that has no name.
    const State = struct { devices: []const struct { name: []const u8, battery: ?u8 } };
    const state = try std.json.parseFromSlice(State, alloc, seen.json.items, .{ .ignore_unknown_fields = true });
    defer state.deinit();
    try std.testing.expectEqual(2, state.value.devices.len);
    try std.testing.expectEqualStrings("Buds", state.value.devices[0].name);
    try std.testing.expectEqual(70, state.value.devices[0].battery);
    try std.testing.expectEqualStrings("Mouse", state.value.devices[1].name);
    try std.testing.expectEqual(null, state.value.devices[1].battery);

    watcher.act(.{ .device = .{ .action = .pair, .mac = mouse } });
    try waitFor(&watcher, &bluez, &seen, "\"busy\":\"AA:");
    try waitFor(&watcher, &bluez, &seen, "\"busy\":null,\"failure\":null");
    try std.testing.expectEqualStrings("RegisterAgent Pair Set Connect UnregisterAgent ", bluez.calls.items);
    // The agent only spoke for the device being paired.
    try std.testing.expectEqual([2]?bool{ true, false }, bluez.allowed);
    try std.testing.expect(bluez.connected);

    bluez.calls.clearRetainingCapacity();
    bluez.refuse = true;
    watcher.act(.{ .device = .{ .action = .disconnect, .mac = mouse } });
    try waitFor(&watcher, &bluez, &seen, "Could not disconnect.");
    bluez.refuse = false;
    watcher.act(.scan);
    watcher.act(.{ .power = false });
    watcher.act(.{ .device = .{ .action = .remove, .mac = mouse } });
    try waitFor(&watcher, &bluez, &seen, "\"busy\":null,\"failure\":null");
    try std.testing.expectEqualStrings("Disconnect StartDiscovery Set RemoveDevice ", bluez.calls.items);

    bluez.leave();
    running = false;
    seen.json.clearRetainingCapacity();
    try waitFor(&watcher, null, &seen, "null");
}
