//! The `org.kde.StatusNotifierWatcher` service, where applications register their items. The tray
//! provides it unless another program does.

const std = @import("std");
const Allocator = std.mem.Allocator;
const dbus = @import("dbus.zig");
const item = @import("item.zig");
const c = dbus.c;

pub const name = "org.kde.StatusNotifierWatcher";
pub const interface = name;
pub const address: dbus.Address = .{ .dest = name, .path = "/StatusNotifierWatcher" };

const introspection =
    \\<!DOCTYPE node PUBLIC "-//freedesktop//DTD D-BUS Object Introspection 1.0//EN"
    \\ "http://www.freedesktop.org/standards/dbus/1.0/introspect.dtd">
    \\<node>
    \\  <interface name="org.kde.StatusNotifierWatcher">
    \\    <method name="RegisterStatusNotifierItem">
    \\      <arg name="service" type="s" direction="in"/>
    \\    </method>
    \\    <method name="RegisterStatusNotifierHost">
    \\      <arg name="service" type="s" direction="in"/>
    \\    </method>
    \\    <signal name="StatusNotifierItemRegistered">
    \\      <arg name="service" type="s"/>
    \\    </signal>
    \\    <signal name="StatusNotifierItemUnregistered">
    \\      <arg name="service" type="s"/>
    \\    </signal>
    \\    <signal name="StatusNotifierHostRegistered"/>
    \\    <property name="RegisteredStatusNotifierItems" type="as" access="read"/>
    \\    <property name="IsStatusNotifierHostRegistered" type="b" access="read"/>
    \\    <property name="ProtocolVersion" type="i" access="read"/>
    \\  </interface>
    \\</node>
;

const properties = [_][:0]const u8{ "RegisteredStatusNotifierItems", "IsStatusNotifierHostRegistered", "ProtocolVersion" };

pub const Watcher = struct {
    allocator: Allocator,
    conn: dbus.Connection,
    /// The tray has the service's name.
    active: bool = false,
    /// Bus name and path of each item.
    items: Names = .empty,
    hosts: Names = .empty,

    const Names = std.ArrayList([:0]const u8);

    pub fn deinit(self: *Watcher) void {
        for ([_]*Names{ &self.items, &self.hosts }) |list| {
            for (list.items) |entry| self.allocator.free(entry);
            list.deinit(self.allocator);
        }
    }

    pub fn addHost(self: *Watcher, host: []const u8) void {
        if (host.len > 0) _ = self.add(&self.hosts, host) catch {};
    }

    /// The item as listed, and whether it is new.
    pub fn addItem(self: *Watcher, service: []const u8, path: []const u8) !struct { [:0]const u8, bool } {
        const id = try std.mem.concat(self.allocator, u8, &.{ service, path });
        defer self.allocator.free(id);
        return self.add(&self.items, id);
    }

    fn add(self: *Watcher, list: *Names, value: []const u8) !struct { [:0]const u8, bool } {
        for (list.items) |entry| if (std.mem.eql(u8, entry, value)) return .{ entry, false };
        const entry = try self.allocator.dupeSentinel(u8, value, 0);
        errdefer self.allocator.free(entry);
        try list.append(self.allocator, entry);
        return .{ entry, true };
    }

    /// Forget the items and host of a bus name that is gone.
    pub fn remove(self: *Watcher, bus_name: []const u8) void {
        var i: usize = 0;
        while (i < self.items.items.len) {
            const service, _ = item.splitId(self.items.items[i], "").?;
            if (!std.mem.eql(u8, service, bus_name)) {
                i += 1;
                continue;
            }
            const id = self.items.orderedRemove(i);
            defer self.allocator.free(id);
            if (self.active) self.emit("StatusNotifierItemUnregistered", .{id});
        }
        for (self.hosts.items, 0..) |host, h| if (std.mem.eql(u8, host, bus_name)) {
            self.allocator.free(self.hosts.orderedRemove(h));
            break;
        };
    }

    /// Answer a method call. Returns the item it registered, if any, as listed.
    pub fn handleCall(self: *Watcher, msg: dbus.Message) ?[]const u8 {
        if (isCall(msg, c.DBUS_INTERFACE_PEER, "Ping")) {
            self.reply(msg, .{});
        } else if (isCall(msg, c.DBUS_INTERFACE_INTROSPECTABLE, "Introspect")) {
            self.reply(msg, .{introspection});
        } else if (isCall(msg, interface, "RegisterStatusNotifierItem")) {
            // At once, so that the caller is free to answer when it is asked for its properties.
            self.reply(msg, .{});
            c.dbus_connection_flush(self.conn);

            const sender = c.dbus_message_get_sender(msg);
            const service, const path = item.splitId(
                dbus.stringArg(msg) orelse "",
                if (sender != null) std.mem.span(sender) else "",
            ) orelse return null;
            const id, const is_new = self.addItem(service, path) catch return null;
            if (is_new) self.emit("StatusNotifierItemRegistered", .{id});
            return id;
        } else if (isCall(msg, interface, "RegisterStatusNotifierHost")) {
            self.addHost(dbus.stringArg(msg) orelse "");
            self.reply(msg, .{});
            self.emit("StatusNotifierHostRegistered", .{});
        } else if (isCall(msg, c.DBUS_INTERFACE_PROPERTIES, "Get")) {
            var args: dbus.Iter = .init(msg);
            args.next(); // interface
            const property = args.string() orelse "";
            for (properties) |known| if (std.mem.eql(u8, known, property)) {
                const answer = c.dbus_message_new_method_return(msg) orelse return null;
                var out: c.DBusMessageIter = .{};
                c.dbus_message_iter_init_append(answer, &out);
                self.appendProperty(&out, known);
                dbus.send(self.conn, answer);
                return null;
            };
            self.replyError(msg, c.DBUS_ERROR_INVALID_ARGS, "Unknown property");
        } else if (isCall(msg, c.DBUS_INTERFACE_PROPERTIES, "GetAll")) {
            const answer = c.dbus_message_new_method_return(msg) orelse return null;
            var out: c.DBusMessageIter = .{};
            var dict: c.DBusMessageIter = .{};
            c.dbus_message_iter_init_append(answer, &out);
            _ = c.dbus_message_iter_open_container(&out, c.DBUS_TYPE_ARRAY, "{sv}", &dict);
            for (properties) |property| {
                var entry: c.DBusMessageIter = .{};
                _ = c.dbus_message_iter_open_container(&dict, c.DBUS_TYPE_DICT_ENTRY, null, &entry);
                _ = c.dbus_message_iter_append_basic(&entry, c.DBUS_TYPE_STRING, @ptrCast(&property.ptr));
                self.appendProperty(&entry, property);
                _ = c.dbus_message_iter_close_container(&dict, &entry);
            }
            _ = c.dbus_message_iter_close_container(&out, &dict);
            dbus.send(self.conn, answer);
        } else {
            self.replyError(msg, c.DBUS_ERROR_UNKNOWN_METHOD, "Unknown method");
        }
        return null;
    }

    /// Add the value of one of `properties`, as a variant.
    fn appendProperty(self: *Watcher, out: *c.DBusMessageIter, property: []const u8) void {
        var variant: c.DBusMessageIter = .{};
        if (std.mem.eql(u8, property, "RegisteredStatusNotifierItems")) {
            var list: c.DBusMessageIter = .{};
            _ = c.dbus_message_iter_open_container(out, c.DBUS_TYPE_VARIANT, "as", &variant);
            _ = c.dbus_message_iter_open_container(&variant, c.DBUS_TYPE_ARRAY, "s", &list);
            for (self.items.items) |id| _ = c.dbus_message_iter_append_basic(&list, c.DBUS_TYPE_STRING, @ptrCast(&id.ptr));
            _ = c.dbus_message_iter_close_container(&variant, &list);
        } else if (std.mem.eql(u8, property, "IsStatusNotifierHostRegistered")) {
            const registered: c.dbus_bool_t = @intFromBool(self.hosts.items.len > 0);
            _ = c.dbus_message_iter_open_container(out, c.DBUS_TYPE_VARIANT, "b", &variant);
            _ = c.dbus_message_iter_append_basic(&variant, c.DBUS_TYPE_BOOLEAN, &registered);
        } else {
            const version: i32 = 0;
            _ = c.dbus_message_iter_open_container(out, c.DBUS_TYPE_VARIANT, "i", &variant);
            _ = c.dbus_message_iter_append_basic(&variant, c.DBUS_TYPE_INT32, &version);
        }
        _ = c.dbus_message_iter_close_container(out, &variant);
    }

    fn reply(self: *Watcher, msg: dbus.Message, args: anytype) void {
        if (c.dbus_message_get_no_reply(msg) != 0) return;
        const answer = c.dbus_message_new_method_return(msg) orelse return;
        dbus.append(answer, args);
        dbus.send(self.conn, answer);
    }

    fn replyError(self: *Watcher, msg: dbus.Message, error_name: [*:0]const u8, text: [*:0]const u8) void {
        if (c.dbus_message_get_no_reply(msg) != 0) return;
        dbus.send(self.conn, c.dbus_message_new_error(msg, error_name, text) orelse return);
    }

    fn emit(self: *Watcher, member: [*:0]const u8, args: anytype) void {
        const signal = c.dbus_message_new_signal(address.path, interface, member) orelse return;
        dbus.append(signal, args);
        dbus.send(self.conn, signal);
    }
};

fn isCall(msg: dbus.Message, iface: [*:0]const u8, method: [*:0]const u8) bool {
    return c.dbus_message_is_method_call(msg, iface, method) != 0;
}

test "items and hosts are listed once and leave with their bus name" {
    var watcher: Watcher = .{ .allocator = std.testing.allocator, .conn = undefined };
    defer watcher.deinit();
    const id, const is_new = try watcher.addItem(":1.5", "/StatusNotifierItem");
    try std.testing.expectEqualStrings(":1.5/StatusNotifierItem", id);
    try std.testing.expect(is_new);
    try std.testing.expect(!(try watcher.addItem(":1.5", "/StatusNotifierItem"))[1]);
    _ = try watcher.addItem(":1.50", "/other");
    watcher.addHost(":1.5");

    watcher.remove(":1.5");
    try std.testing.expectEqual(1, watcher.items.items.len);
    try std.testing.expectEqualStrings(":1.50/other", watcher.items.items[0]);
    try std.testing.expectEqual(0, watcher.hosts.items.len);
}
