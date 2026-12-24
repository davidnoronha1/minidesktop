//! Shorthand for libdbus, for the tray and for Bluetooth.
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

/// Queue a call and return its serial number, which its reply carries; 0 if that failed.
pub fn start(conn: Connection, to: Address, iface: [*:0]const u8, member: [*:0]const u8, args: anytype) u32 {
    const msg = methodCall(to, iface, member, args) orelse return 0;
    defer c.dbus_message_unref(msg);
    var serial: u32 = 0;
    return if (c.dbus_connection_send(conn, msg, &serial) != 0) serial else 0;
}

/// Add the arguments in the tuple `args`, each as for `write`.
pub fn append(msg: Message, args: anytype) void {
    var out: c.DBusMessageIter = .{};
    c.dbus_message_iter_init_append(msg, &out);
    inline for (args) |arg| write(&out, arg);
}

/// Add a bool, u8, i32, u32 or string; `.{ .path = p }` is an object path and `.{ .variant = v }`
/// a variant holding `v`.
pub fn write(out: *c.DBusMessageIter, value: anytype) void {
    const kind = comptime kindOf(@TypeOf(value));
    if (kind == c.DBUS_TYPE_VARIANT) {
        const inner = comptime kindOf(@TypeOf(value.variant));
        var variant: c.DBusMessageIter = .{};
        _ = c.dbus_message_iter_open_container(out, kind, &[_:0]u8{inner}, &variant);
        write(&variant, value.variant);
        _ = c.dbus_message_iter_close_container(out, &variant);
        return;
    }
    const basic = switch (kind) {
        c.DBUS_TYPE_BOOLEAN => @as(c.dbus_bool_t, @intFromBool(value)),
        c.DBUS_TYPE_STRING => @as([*:0]const u8, value),
        c.DBUS_TYPE_OBJECT_PATH => @as([*:0]const u8, value.path),
        else => value,
    };
    _ = c.dbus_message_iter_append_basic(out, kind, @ptrCast(&basic));
}

fn kindOf(T: type) u8 {
    return switch (T) {
        bool => c.DBUS_TYPE_BOOLEAN,
        u8 => c.DBUS_TYPE_BYTE,
        i32 => c.DBUS_TYPE_INT32,
        u32 => c.DBUS_TYPE_UINT32,
        else => if (@typeInfo(T) != .@"struct")
            c.DBUS_TYPE_STRING
        else if (@hasField(T, "path"))
            c.DBUS_TYPE_OBJECT_PATH
        else
            c.DBUS_TYPE_VARIANT,
    };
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

    pub fn byte(self: *Iter) ?u8 {
        if (self.kind() != c.DBUS_TYPE_BYTE) return null;
        return self.basic(u8);
    }

    /// The next key and value inside a dictionary whose keys are strings or object paths.
    pub fn entry(self: *Iter) ?struct { [:0]const u8, Iter } {
        while (self.enter(c.DBUS_TYPE_DICT_ENTRY)) |inside| {
            var pair = inside;
            self.next();
            const key = pair.string() orelse continue;
            pair.next();
            return .{ key, pair };
        }
        return null;
    }

    /// The next key and value inside an `a{sv}`.
    pub fn property(self: *Iter) ?struct { []const u8, Iter } {
        while (self.entry()) |pair| {
            const key, var value = pair;
            return .{ key, value.enter(c.DBUS_TYPE_VARIANT) orelse continue };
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
    const msg = methodCall(.{ .dest = ":1.1", .path = "/a" }, "a.b", "C", .{
        @as(i32, -4), "text", @as(u32, 7), .{ .path = "/b" }, .{ .variant = true },
    }).?;
    defer c.dbus_message_unref(msg);
    try std.testing.expectEqualStrings("isuov", std.mem.span(c.dbus_message_get_signature(msg)));

    var args: Iter = .init(msg);
    try std.testing.expectEqual(null, args.string());
    try std.testing.expectEqual(-4, args.int());
    args.next();
    try std.testing.expectEqualStrings("text", args.string().?);
    args.next();
    args.next();
    try std.testing.expectEqualStrings("/b", args.string().?);
    args.next();
    var variant = args.enter(c.DBUS_TYPE_VARIANT).?;
    try std.testing.expectEqual(true, variant.boolean());
    args.next();
    try std.testing.expectEqual(c.DBUS_TYPE_INVALID, args.kind());
}

test "a message without arguments reads as empty" {
    const msg = methodCall(.{ .dest = ":1.1", .path = "/a" }, "a.b", "C", .{}).?;
    defer c.dbus_message_unref(msg);
    try std.testing.expectEqual(null, stringArg(msg));
}
