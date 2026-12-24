const std = @import("std");
const dbus = @import("dbus");
const c = dbus.c;
const methodCall = dbus.methodCall;
const Iter = dbus.Iter;
const stringArg = dbus.stringArg;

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
