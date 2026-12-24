//! An item's menu, read from and clicked in the application over `com.canonical.dbusmenu`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const icons_mod = @import("../icons.zig");
const Icons = icons_mod.Icons;
const dbus = @import("dbus.zig");
const c = dbus.c;

pub const interface = "com.canonical.dbusmenu";

/// Between the labels in `Entry.path`.
const path_separator = "\x1f";

/// One line of the menu, as the page gets it.
pub const Entry = struct {
    id: i32,
    label: []const u8 = "",
    /// Labels from the top of the menu down to this entry; empty if choosing it does nothing.
    path: []const u8 = "",
    /// 0 at the top level, 1 in a submenu, and so on.
    depth: u8 = 0,
    enabled: bool = true,
    separator: bool = false,
    submenu: bool = false,
    toggle: ?Toggle = null,
    checked: bool = false,
    /// A `data:` URL.
    icon: ?[]const u8 = null,

    const Toggle = enum { checkmark, radio };
};

/// The whole menu at `at`, flattened. With `opening`, the application is told first, because some
/// only fill it in then. Null if there is none.
pub fn load(arena: Allocator, conn: dbus.Connection, icons: *const Icons, at: dbus.Address, opening: bool) !?[]const Entry {
    if (opening) aboutToShow(conn, at, 0);
    var layout = try fetch(arena, conn, icons, at);
    if (opening and layout.submenus.items.len > 0) {
        for (layout.submenus.items) |id| aboutToShow(conn, at, id);
        layout = try fetch(arena, conn, icons, at);
    }
    return if (layout.entries.items.len > 0) layout.entries.items else null;
}

/// Choose the entry that had `id` and `path` when the menu was last read.
pub fn click(arena: Allocator, conn: dbus.Connection, icons: *const Icons, at: dbus.Address, id: i32, path: []const u8) !void {
    if (path.len == 0) return;
    const layout = try fetch(arena, conn, icons, at);
    const current = if (layout.entries.items.len > 0) currentId(layout.entries.items, id, path) orelse return else id;

    // Event(id, "clicked", variant data, uint32 time)
    const msg = dbus.methodCall(at, interface, "Event", .{ current, "clicked" }) orelse return;
    var args: c.DBusMessageIter = .{};
    var data: c.DBusMessageIter = .{};
    const zero: i32 = 0;
    c.dbus_message_iter_init_append(msg, &args);
    _ = c.dbus_message_iter_open_container(&args, c.DBUS_TYPE_VARIANT, "i", &data);
    _ = c.dbus_message_iter_append_basic(&data, c.DBUS_TYPE_INT32, &zero);
    _ = c.dbus_message_iter_close_container(&args, &data);
    dbus.append(msg, .{@as(u32, 0)});
    c.dbus_message_set_no_reply(msg, 1);
    dbus.send(conn, msg);
}

/// Applications renumber entries when they rebuild a menu (nm-applet does so while it is
/// open), so find the chosen entry again in a fresh layout. Null if it is gone.
fn currentId(entries: []const Entry, id: i32, path: []const u8) ?i32 {
    var found: ?i32 = null;
    for (entries) |e| {
        if (!std.mem.eql(u8, e.path, path)) continue;
        if (e.id == id) return id;
        if (found == null) found = e.id;
    }
    return found;
}

fn aboutToShow(conn: dbus.Connection, at: dbus.Address, id: i32) void {
    c.dbus_message_unref(dbus.call(conn, 300, at, interface, "AboutToShow", .{id}) orelse return);
}

fn fetch(arena: Allocator, conn: dbus.Connection, icons: *const Icons, at: dbus.Address) !Layout {
    var layout: Layout = .{ .arena = arena, .icons = icons };
    // GetLayout(parent, depth: all, property names: all)
    const msg = dbus.methodCall(at, interface, "GetLayout", .{ @as(i32, 0), @as(i32, -1) }) orelse return layout;
    defer c.dbus_message_unref(msg);
    const names: [*]const [*:0]const u8 = &.{};
    _ = c.dbus_message_append_args(msg, c.DBUS_TYPE_ARRAY, c.DBUS_TYPE_STRING, &names, @as(c_int, 0), c.DBUS_TYPE_INVALID);
    const reply = c.dbus_connection_send_with_reply_and_block(conn, msg, 1000, null) orelse return layout;
    defer c.dbus_message_unref(reply);

    var args: dbus.Iter = .init(reply);
    args.next(); // revision
    try layout.addNode(&args, 0, "");
    tidySeparators(&layout.entries);
    return layout;
}

const Layout = struct {
    arena: Allocator,
    icons: *const Icons,
    entries: std.ArrayList(Entry) = .empty,
    /// Their ids.
    submenus: std.ArrayList(i32) = .empty,

    /// Add a node, `(ia{sv}av)`, and what is below it. The root, at depth 0, has no entry.
    fn addNode(self: *Layout, node: *dbus.Iter, depth: u8, parent_path: []const u8) Allocator.Error!void {
        if (depth > 16 or self.entries.items.len >= 512) return;
        var fields = node.enter(c.DBUS_TYPE_STRUCT) orelse return;
        var entry: Entry = .{ .id = fields.int() orelse return, .depth = depth -| 1 };

        fields.next();
        var visible = true;
        var label: []const u8 = "";
        var icon_name: []const u8 = "";
        var icon_data: []const u8 = "";
        if (fields.enter(c.DBUS_TYPE_ARRAY)) |inside| {
            var dict = inside;
            while (dict.property()) |property| {
                const key, var value = property;
                switch (std.meta.stringToEnum(Key, key) orelse continue) {
                    .label => label = value.string() orelse label,
                    .enabled => entry.enabled = value.boolean() orelse true,
                    .visible => visible = value.boolean() orelse true,
                    .type => entry.separator = std.mem.eql(u8, value.string() orelse "", "separator"),
                    .@"icon-name" => icon_name = value.string() orelse "",
                    .@"icon-data" => icon_data = value.bytes(),
                    .@"children-display" => entry.submenu = std.mem.eql(u8, value.string() orelse "", "submenu"),
                    .@"toggle-type" => entry.toggle = std.meta.stringToEnum(Entry.Toggle, value.string() orelse ""),
                    .@"toggle-state" => entry.checked = value.int() == 1,
                }
            }
        }
        // blueman marks the active audio profile with an icon, not a toggle.
        if (std.mem.eql(u8, icon_name, "dialog-ok")) {
            entry.toggle = .radio;
            entry.checked = true;
            icon_name = "";
        }

        var path: []const u8 = "";
        if (depth > 0) {
            if (!visible) return;
            if (entry.separator) return self.entries.append(self.arena, .{ .id = entry.id, .depth = entry.depth, .separator = true });
            entry.label = try cleanLabel(self.arena, label);
            if (entry.label.len == 0) return;
            path = try std.mem.concat(self.arena, u8, &.{ parent_path, path_separator, entry.label });
            if (entry.enabled and !entry.submenu) entry.path = path;
            entry.icon = if (icon_data.len > 0 and icon_data.len <= 64 * 1024)
                try icons_mod.encodeDataUrl(self.arena, "image/png", icon_data)
            else
                self.icons.find(self.arena, icon_name, "");
            try self.entries.append(self.arena, entry);
            if (!entry.enabled) return;
            if (entry.submenu) try self.submenus.append(self.arena, entry.id);
        }

        fields.next();
        var children = fields.enter(c.DBUS_TYPE_ARRAY) orelse return;
        while (children.enter(c.DBUS_TYPE_VARIANT)) |inside| : (children.next()) {
            var child = inside;
            try self.addNode(&child, depth + 1, path);
        }
    }

    /// The properties that are read, named as on the bus.
    const Key = enum { label, enabled, visible, type, @"icon-name", @"icon-data", @"children-display", @"toggle-type", @"toggle-state" };
};

/// Hidden entries leave separators at either end or next to each other; drop those, as GTK does.
fn tidySeparators(entries: *std.ArrayList(Entry)) void {
    var kept: usize = 0;
    for (entries.items) |e| {
        if (e.separator and (kept == 0 or entries.items[kept - 1].separator)) continue;
        entries.items[kept] = e;
        kept += 1;
    }
    if (kept > 0 and entries.items[kept - 1].separator) kept -= 1;
    entries.shrinkRetainingCapacity(kept);
}

/// Without the `_` before a shortcut letter (`__` is a real one), on one line.
fn cleanLabel(allocator: Allocator, raw: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = try .initCapacity(allocator, raw.len);
    var i: usize = 0;
    while (i < raw.len) : (i += 1) {
        if (raw[i] == '_') {
            if (i + 1 == raw.len or raw[i + 1] != '_') continue;
            i += 1;
        }
        out.appendAssumeCapacity(if (std.ascii.isWhitespace(raw[i])) ' ' else raw[i]);
    }
    return std.mem.trim(u8, out.items, " ");
}

test "cleanLabel strips mnemonics and normalizes whitespace" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings("Disconnect Now", try cleanLabel(arena.allocator(), "_Disconnect\tNow"));
    try std.testing.expectEqualStrings("Save _As...", try cleanLabel(arena.allocator(), "Save __As...\n"));
    try std.testing.expectEqualStrings("Quit", try cleanLabel(arena.allocator(), "Quit_"));
}

test "tidySeparators drops leading, repeated and trailing separators" {
    var buf: [6]Entry = undefined;
    var entries: std.ArrayList(Entry) = .initBuffer(&buf);
    for ([_]bool{ true, false, true, true, false, true }, 0..) |separator, i| {
        entries.appendAssumeCapacity(.{ .id = @intCast(i), .separator = separator });
    }
    tidySeparators(&entries);
    try std.testing.expectEqual(3, entries.items.len);
    for ([_]i32{ 1, 2, 4 }, entries.items) |id, e| try std.testing.expectEqual(id, e.id);
}

test "currentId follows an entry to its new id" {
    const entries = [_]Entry{ .{ .id = 7, .path = "\x1fDisconnect" }, .{ .id = 8, .path = "\x1fDisconnect" } };
    try std.testing.expectEqual(8, currentId(&entries, 8, "\x1fDisconnect"));
    try std.testing.expectEqual(7, currentId(&entries, 3, "\x1fDisconnect"));
    try std.testing.expectEqual(null, currentId(&entries, 7, "\x1fConnect"));
}
