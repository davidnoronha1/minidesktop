//! For the tests that play a program on the bus: writes nested arguments.

const std = @import("std");
const dbus = @import("dbus");
const c = dbus.c;

/// Begin a container inside `parent`; end it with `close`.
pub fn open(parent: *c.DBusMessageIter, kind: c_int, signature: ?[*:0]const u8) *c.DBusMessageIter {
    const child = std.testing.allocator.create(c.DBusMessageIter) catch @panic("OOM");
    _ = c.dbus_message_iter_open_container(parent, kind, signature, child);
    return child;
}

pub fn close(parent: *c.DBusMessageIter, child: *c.DBusMessageIter) void {
    _ = c.dbus_message_iter_close_container(parent, child);
    std.testing.allocator.destroy(child);
}

/// Add an entry to an `a{sv}`; `value` is as for `dbus.write`.
pub fn property(dict: *c.DBusMessageIter, key: [:0]const u8, value: anytype) void {
    const entry = open(dict, c.DBUS_TYPE_DICT_ENTRY, null);
    dbus.write(entry, key);
    dbus.write(entry, .{ .variant = value });
    close(dict, entry);
}
