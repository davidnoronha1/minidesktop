//! The tray against a small application on a real bus. Run it with `zig build test`, which starts
//! a private bus for it.

const std = @import("std");
const aerogel = @import("aerogel");
const dbus = @import("dbus");
const watcher = @import("../src/tray/watcher.zig");
const Tray = @import("../src/tray/tray.zig").Tray;
const Icons = @import("../src/icons.zig").Icons;
const open = @import("test_bus.zig").open;
const close = @import("test_bus.zig").close;
const property = @import("test_bus.zig").property;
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
            property(dict, "Title", "Example");
            property(dict, "Status", "Active");
            property(dict, "Menu", .{ .path = "/menu" });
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
        if (label) |text| property(dict, "label", text);
        close(out, dict);
        return open(out, c.DBUS_TYPE_ARRAY, "v");
    }
};

/// The tray's latest JSON.
const Shown = struct {
    mutex: std.Io.Mutex = .init,
    json: std.ArrayList(u8) = .empty,

    fn change(ctx: ?*anyopaque, json: []const u8) void {
        const self: *Shown = @ptrCast(@alignCast(ctx.?));
        self.mutex.lockUncancelable(std.testing.io);
        defer self.mutex.unlock(std.testing.io);
        self.json.clearRetainingCapacity();
        self.json.appendSlice(std.testing.allocator, json) catch {};
    }

    /// Serve the application until the JSON has `text`, or lacks it if not `present`.
    fn waitFor(self: *Shown, app: ?*App, text: []const u8, present: bool) !void {
        for (0..500) |_| {
            if (app) |a| a.serve() else try std.Io.sleep(std.testing.io, .fromMilliseconds(10), .awake);
            self.mutex.lockUncancelable(std.testing.io);
            defer self.mutex.unlock(std.testing.io);
            if ((std.mem.indexOf(u8, self.json.items, text) != null) == present) return;
        }
        std.debug.print("waited for {s}\nthe tray has {s}\n", .{ text, self.json.items });
        return error.Timeout;
    }
};

test "an item registers, opens its menu, is clicked and leaves" {
    var shown: Shown = .{};
    defer shown.json.deinit(std.testing.allocator);
    var loop: aerogel.Tasks = try .init(std.testing.allocator, std.testing.io);
    defer loop.deinit();
    try loop.start();
    const icons: Icons = .{ .io = std.testing.io, .app_dirs = &.{}, .icon_dirs = &.{}, .themes = &.{} };
    const tray: *Tray = try .create(std.testing.allocator, &loop, &icons, .{ .ctx = &shown, .on_change = Shown.change });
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
    try shown.waitFor(&app, "\"title\":\"Example\"", true);
    try shown.waitFor(&app, "\"hasMenu\":true,\"menu\":null", true);

    const id = try std.fmt.allocPrint(std.testing.allocator, "{s}/item", .{c.dbus_bus_get_unique_name(app.conn)});
    defer std.testing.allocator.free(id);
    tray.send(.{ .kind = .activate, .id = id });
    try shown.waitFor(&app, "{\"id\":11,\"label\":\"Connect\"", true);
    try shown.waitFor(&app, "{\"id\":12,\"label\":\"Quit\"", true);

    // It says that the menu has changed.
    app.label = "Disconnect";
    dbus.send(app.conn, c.dbus_message_new_signal("/menu", "com.canonical.dbusmenu", "LayoutUpdated").?);
    try shown.waitFor(&app, "{\"id\":21,\"label\":\"Disconnect\"", true);

    // By now the entry has another id.
    tray.send(.{ .kind = .menu_click, .id = id, .entry = 22, .path = "\x1fQuit" });
    for (0..500) |_| {
        if (app.clicked != null) break;
        app.serve();
    }
    try std.testing.expectEqual(32, app.clicked);

    tray.send(.{ .kind = .menu_close });
    try shown.waitFor(&app, "Disconnect", false);

    app.leave();
    running = false;
    try shown.waitFor(null, "Example", false);
}
