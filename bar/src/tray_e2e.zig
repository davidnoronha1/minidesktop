//! The tray against a small application on a real bus. Run it with `zig build test`, which starts
//! a private bus for it.

const std = @import("std");
const dbus = @import("tray/dbus.zig");
const watcher = @import("tray/watcher.zig");
const Tray = @import("tray/tray.zig").Tray;
const Icons = @import("icons.zig").Icons;
const c = dbus.c;

/// An item with a menu but no Activate method, like nm-applet.
const App = struct {
    conn: dbus.Connection,
    /// Added to the menu's ids; grows each time it is read, as when an application rebuilds it.
    renumbered: i32 = 0,
    label: [:0]const u8 = "_Connect",
    clicked: ?i32 = null,

    fn start() !App {
        const conn = c.dbus_bus_get_private(c.DBUS_BUS_SESSION, null) orelse return error.NoBus;
        c.dbus_connection_set_exit_on_disconnect(conn, 0);
        return .{ .conn = conn };
    }

    fn leave(self: *App) void {
        c.dbus_connection_close(self.conn);
        c.dbus_connection_unref(self.conn);
    }

    fn serve(self: *App) void {
        _ = c.dbus_connection_read_write(self.conn, 10);
        while (c.dbus_connection_pop_message(self.conn)) |msg| {
            defer c.dbus_message_unref(msg);
            if (c.dbus_message_get_type(msg) == c.DBUS_MESSAGE_TYPE_METHOD_CALL) self.answer(msg);
        }
    }

    fn answer(self: *App, msg: dbus.Message) void {
        const member = std.mem.span(c.dbus_message_get_member(msg));
        if (std.mem.eql(u8, member, "Event")) {
            var args: dbus.Iter = .init(msg);
            self.clicked = args.int();
            return;
        }
        const reply = c.dbus_message_new_method_return(msg).?;
        var out: c.DBusMessageIter = .{};
        c.dbus_message_iter_init_append(reply, &out);
        if (std.mem.eql(u8, member, "GetAll")) {
            const dict = open(&out, c.DBUS_TYPE_ARRAY, "{sv}");
            property(dict, "Title", c.DBUS_TYPE_STRING, "Example");
            property(dict, "Status", c.DBUS_TYPE_STRING, "Active");
            property(dict, "Menu", c.DBUS_TYPE_OBJECT_PATH, "/menu");
            close(&out, dict);
        } else if (std.mem.eql(u8, member, "GetLayout")) {
            self.renumbered += 10;
            const revision: u32 = 1;
            _ = c.dbus_message_iter_append_basic(&out, c.DBUS_TYPE_UINT32, &revision);
            const root = open(&out, c.DBUS_TYPE_STRUCT, null);
            const root_children = node(root, 0, null);
            for ([_][:0]const u8{ self.label, "Quit" }, 1..) |label, id| {
                const variant = open(root_children, c.DBUS_TYPE_VARIANT, "(ia{sv}av)");
                const entry = open(variant, c.DBUS_TYPE_STRUCT, null);
                close(entry, node(entry, @as(i32, @intCast(id)) + self.renumbered, label));
                close(variant, entry);
                close(root_children, variant);
            }
            close(root, root_children);
            close(&out, root);
        } else if (std.mem.eql(u8, member, "AboutToShow")) {
            const needs_update: c.dbus_bool_t = 0;
            _ = c.dbus_message_iter_append_basic(&out, c.DBUS_TYPE_BOOLEAN, &needs_update);
        } else {
            c.dbus_message_unref(reply);
            return dbus.send(self.conn, c.dbus_message_new_error(msg, c.DBUS_ERROR_UNKNOWN_METHOD, "no").?);
        }
        dbus.send(self.conn, reply);
    }

    /// The id and properties of a menu entry. Returns its list of children, still open.
    fn node(out: *c.DBusMessageIter, id: i32, label: ?[:0]const u8) *c.DBusMessageIter {
        _ = c.dbus_message_iter_append_basic(out, c.DBUS_TYPE_INT32, &id);
        const dict = open(out, c.DBUS_TYPE_ARRAY, "{sv}");
        if (label) |text| property(dict, "label", c.DBUS_TYPE_STRING, text);
        close(out, dict);
        return open(out, c.DBUS_TYPE_ARRAY, "v");
    }

    fn property(dict: *c.DBusMessageIter, key: [*:0]const u8, kind: c_int, value: [*:0]const u8) void {
        const entry = open(dict, c.DBUS_TYPE_DICT_ENTRY, null);
        _ = c.dbus_message_iter_append_basic(entry, c.DBUS_TYPE_STRING, @ptrCast(&key));
        const variant = open(entry, c.DBUS_TYPE_VARIANT, &[_:0]u8{@intCast(kind)});
        _ = c.dbus_message_iter_append_basic(variant, kind, @ptrCast(&value));
        close(entry, variant);
        close(dict, entry);
    }

    fn open(parent: *c.DBusMessageIter, kind: c_int, signature: ?[*:0]const u8) *c.DBusMessageIter {
        const child = std.testing.allocator.create(c.DBusMessageIter) catch @panic("OOM");
        _ = c.dbus_message_iter_open_container(parent, kind, signature, child);
        return child;
    }

    fn close(parent: *c.DBusMessageIter, child: *c.DBusMessageIter) void {
        _ = c.dbus_message_iter_close_container(parent, child);
        std.testing.allocator.destroy(child);
    }
};

/// Serve the application until the tray's JSON has `text`, or lacks it if not `present`.
fn waitFor(tray: *Tray, app: ?*App, text: []const u8, present: bool) !void {
    var last: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer last.deinit();
    for (0..500) |_| {
        if (app) |a| a.serve() else try std.Io.sleep(std.testing.io, .fromMilliseconds(10), .awake);
        last.clearRetainingCapacity();
        var s: std.json.Stringify = .{ .writer = &last.writer };
        try tray.writeJson(&s);
        if ((std.mem.indexOf(u8, last.written(), text) != null) == present) return;
    }
    std.debug.print("waited for {s}\nthe tray has {s}\n", .{ text, last.written() });
    return error.Timeout;
}

test "an item registers, opens its menu, is clicked and leaves" {
    const ignore = struct {
        fn change(_: ?*anyopaque) void {}
    }.change;
    const icons: Icons = .{ .io = std.testing.io, .app_dirs = &.{}, .icon_dirs = &.{}, .themes = &.{} };
    const tray: *Tray = try .create(std.testing.allocator, std.testing.io, &icons, ignore, null);
    defer tray.destroy();

    var app: App = try .start();
    var running = true;
    defer if (running) app.leave();
    // The watcher may not be there yet. The second name isn't valid and has to be ignored.
    for (0..500) |_| {
        if (c.dbus_bus_name_has_owner(app.conn, watcher.name, null) != 0) break;
        try std.Io.sleep(std.testing.io, .fromMilliseconds(10), .awake);
    }
    for ([_][:0]const u8{ "/item", "not a name" }) |id| {
        dbus.notify(app.conn, watcher.address, watcher.interface, "RegisterStatusNotifierItem", .{id});
    }
    try waitFor(tray, &app, "\"title\":\"Example\"", true);
    try waitFor(tray, &app, "\"hasMenu\":true,\"menu\":null", true);

    const id = try std.fmt.allocPrint(std.testing.allocator, "{s}/item", .{c.dbus_bus_get_unique_name(app.conn)});
    defer std.testing.allocator.free(id);
    tray.send(.{ .kind = .activate, .id = id });
    try waitFor(tray, &app, "{\"id\":11,\"label\":\"Connect\"", true);
    try waitFor(tray, &app, "{\"id\":12,\"label\":\"Quit\"", true);

    // It says that the menu has changed.
    app.label = "Disconnect";
    dbus.send(app.conn, c.dbus_message_new_signal("/menu", "com.canonical.dbusmenu", "LayoutUpdated").?);
    try waitFor(tray, &app, "{\"id\":21,\"label\":\"Disconnect\"", true);

    // By now the entry has another id.
    tray.send(.{ .kind = .menu_click, .id = id, .entry = 22, .path = "\x1fQuit" });
    for (0..500) |_| {
        if (app.clicked != null) break;
        app.serve();
    }
    try std.testing.expectEqual(32, app.clicked);

    tray.send(.{ .kind = .menu_close });
    try waitFor(tray, &app, "Disconnect", false);

    app.leave();
    running = false;
    try waitFor(tray, null, "Example", false);
}
