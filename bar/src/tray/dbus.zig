//! Shorthand for what the tray does with libdbus.
//!
//! Errors are passed as null: a failed call has no reply, which is all that matters here. (Zig
//! can't create a `DBusError` anyway, because it has bit fields.)

const std = @import("std");
pub const c = @import("libdbus");

pub const Connection = *c.DBusConnection;
pub const Message = *c.DBusMessage;

/// Where an object is: the bus name to send to and the object's path.
pub const Address = struct { dest: [:0]const u8, path: [:0]const u8 };

/// A method call. `args` is a tuple as for `append`.
pub fn methodCall(to: Address, iface: [*:0]const u8, member: [*:0]const u8, args: anytype) ?Message {
    const msg = c.dbus_message_new_method_call(to.dest, to.path, iface, member) orelse return null;
    append(msg, args);
    return msg;
}

/// Call and wait for the reply, which the caller unrefs; null if it failed or took too long.
pub fn call(conn: Connection, timeout_ms: c_int, to: Address, iface: [*:0]const u8, member: [*:0]const u8, args: anytype) ?Message {
    const msg = methodCall(to, iface, member, args) orelse return null;
    defer c.dbus_message_unref(msg);
    return c.dbus_connection_send_with_reply_and_block(conn, msg, timeout_ms, null);
}

/// Call without wanting a reply.
pub fn notify(conn: Connection, to: Address, iface: [*:0]const u8, member: [*:0]const u8, args: anytype) void {
    const msg = methodCall(to, iface, member, args) orelse return;
    c.dbus_message_set_no_reply(msg, 1);
    send(conn, msg);
}

/// Queue `msg` and give up the reference to it.
pub fn send(conn: Connection, msg: Message) void {
    _ = c.dbus_connection_send(conn, msg, null);
    c.dbus_message_unref(msg);
}

/// Add the arguments in the tuple `args`: i32, u32 or strings.
pub fn append(msg: Message, args: anytype) void {
    inline for (args) |arg| {
        const kind, const value = switch (@TypeOf(arg)) {
            i32 => .{ c.DBUS_TYPE_INT32, arg },
            u32 => .{ c.DBUS_TYPE_UINT32, arg },
            else => .{ c.DBUS_TYPE_STRING, @as([*:0]const u8, arg) },
        };
        _ = c.dbus_message_append_args(msg, kind, &value, c.DBUS_TYPE_INVALID);
    }
}

/// The first argument, if it is a string or an object path. Borrowed from the message.
pub fn stringArg(msg: Message) ?[:0]const u8 {
    var args: Iter = .init(msg);
    return args.string();
}

/// Reads arguments in order. What it returns is borrowed from the message.
pub const Iter = struct {
    raw: c.DBusMessageIter = .{},

    pub fn init(msg: Message) Iter {
        var self: Iter = .{};
        _ = c.dbus_message_iter_init(msg, &self.raw);
        return self;
    }

    /// One of `DBUS_TYPE_*`; `DBUS_TYPE_INVALID` past the end.
    pub fn kind(self: *Iter) c_int {
        return c.dbus_message_iter_get_arg_type(&self.raw);
    }

    pub fn next(self: *Iter) void {
        _ = c.dbus_message_iter_next(&self.raw);
    }

    /// What is inside the container here; null if there isn't one of type `container`.
    pub fn enter(self: *Iter, container: c_int) ?Iter {
        if (self.kind() != container) return null;
        var inner: Iter = .{};
        c.dbus_message_iter_recurse(&self.raw, &inner.raw);
        return inner;
    }

    pub fn string(self: *Iter) ?[:0]const u8 {
        const k = self.kind();
        if (k != c.DBUS_TYPE_STRING and k != c.DBUS_TYPE_OBJECT_PATH) return null;
        return std.mem.span(self.basic([*:0]const u8));
    }

    pub fn boolean(self: *Iter) ?bool {
        if (self.kind() != c.DBUS_TYPE_BOOLEAN) return null;
        return self.basic(c.dbus_bool_t) != 0;
    }

    pub fn int(self: *Iter) ?i32 {
        if (self.kind() != c.DBUS_TYPE_INT32) return null;
        return self.basic(i32);
    }

    /// The bytes of an `ay`; empty if it is anything else.
    pub fn bytes(self: *Iter) []const u8 {
        var array = self.enter(c.DBUS_TYPE_ARRAY) orelse return "";
        if (array.kind() != c.DBUS_TYPE_BYTE) return "";
        var ptr: ?[*]const u8 = null;
        var len: c_int = 0;
        c.dbus_message_iter_get_fixed_array(&array.raw, @ptrCast(&ptr), &len);
        return if (ptr) |p| p[0..@intCast(len)] else "";
    }

    /// The next key and value inside an `a{sv}`.
    pub fn property(self: *Iter) ?struct { []const u8, Iter } {
        while (self.enter(c.DBUS_TYPE_DICT_ENTRY)) |inside| {
            var entry = inside;
            self.next();
            const key = entry.string() orelse continue;
            entry.next();
            return .{ key, entry.enter(c.DBUS_TYPE_VARIANT) orelse continue };
        }
        return null;
    }

    fn basic(self: *Iter, T: type) T {
        var value: T = undefined;
        c.dbus_message_iter_get_basic(&self.raw, @ptrCast(&value));
        return value;
    }
};

test "arguments read back as they were added" {
    const msg = methodCall(.{ .dest = ":1.1", .path = "/a" }, "a.b", "C", .{ @as(i32, -4), "text", @as(u32, 7) }).?;
    defer c.dbus_message_unref(msg);
    try std.testing.expectEqualStrings("isu", std.mem.span(c.dbus_message_get_signature(msg)));

    var args: Iter = .init(msg);
    try std.testing.expectEqual(null, args.string());
    try std.testing.expectEqual(-4, args.int());
    args.next();
    try std.testing.expectEqualStrings("text", args.string().?);
    args.next();
    args.next();
    try std.testing.expectEqual(c.DBUS_TYPE_INVALID, args.kind());
}

test "a message without arguments reads as empty" {
    const msg = methodCall(.{ .dest = ":1.1", .path = "/a" }, "a.b", "C", .{}).?;
    defer c.dbus_message_unref(msg);
    try std.testing.expectEqual(null, stringArg(msg));
}
