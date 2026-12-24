//! The tray's side of the bus: keeps the list of items up to date, opens their menus and passes
//! the user's clicks on. Used from the tray's thread only.

const std = @import("std");
const Allocator = std.mem.Allocator;
const dbus = @import("dbus.zig");
const Icons = @import("../icons.zig").Icons;
const item = @import("item.zig");
const menu = @import("menu.zig");
const watcher = @import("watcher.zig");
const c = dbus.c;

const Item = item.Item;

/// `menu` opens the item's menu, which then appears in its JSON until `menu_close`.
/// `menu_click` chooses an entry of it.
pub const Kind = enum { activate, secondary, scroll, menu, menu_close, menu_click };

pub const Command = struct {
    kind: Kind,
    /// The item's, as in the JSON.
    id: []const u8 = "",
    /// For `scroll`.
    delta: i32 = 0,
    /// For `menu_click`: the entry's `id` and `path`.
    entry: i32 = 0,
    path: []const u8 = "",
};

pub const Host = struct {
    allocator: Allocator,
    icons: *const Icons,
    conn: dbus.Connection,
    /// Bus name of this host.
    name: [:0]const u8,
    watcher: watcher.Watcher,
    items: std.ArrayList(Item) = .empty,
    open_menu: ?OpenMenu = null,
    /// What `writeJson` writes is no longer the same.
    changed: bool = false,

    const OpenMenu = struct {
        /// Holds the rest.
        arena: std.heap.ArenaAllocator,
        item_id: []const u8,
        entries: []const menu.Entry,
        /// The application announced a change.
        stale: bool = false,
    };

    /// Joins the bus as a host, and as the watcher if there is none.
    pub fn init(allocator: Allocator, icons: *const Icons, conn: dbus.Connection) !Host {
        const name = try std.fmt.allocPrintSentinel(allocator, "org.kde.StatusNotifierHost-{d}-1", .{std.c.getpid()}, 0);
        var self: Host = .{
            .allocator = allocator,
            .icons = icons,
            .conn = conn,
            .name = name,
            .watcher = .{ .allocator = allocator, .conn = conn },
        };
        _ = c.dbus_bus_request_name(conn, name, 0, null);

        // Before asking the watcher for its items, so as not to miss any.
        for ([_][*:0]const u8{
            "type='signal',interface='" ++ watcher.interface ++ "'",
            "type='signal',interface='" ++ item.interface ++ "'",
            "type='signal',interface='" ++ menu.interface ++ "'",
            "type='signal',sender='org.freedesktop.DBus',interface='org.freedesktop.DBus',member='NameOwnerChanged'",
        }) |rule| c.dbus_bus_add_match(conn, rule, null);

        // Without replacing a watcher there is; the bus passes the name on when that one leaves.
        switch (c.dbus_bus_request_name(conn, watcher.name, 0, null)) {
            c.DBUS_REQUEST_NAME_REPLY_PRIMARY_OWNER, c.DBUS_REQUEST_NAME_REPLY_ALREADY_OWNER => {
                self.watcher.active = true;
                self.watcher.addHost(name);
            },
            else => self.joinWatcher(),
        }
        return self;
    }

    pub fn deinit(self: *Host) void {
        self.closeMenu();
        for (self.items.items) |*it| it.deinit();
        self.items.deinit(self.allocator);
        self.watcher.deinit();
        self.allocator.free(self.name);
    }

    /// Bring everything marked as changed up to date.
    pub fn refresh(self: *Host) void {
        for (self.items.items) |*it| {
            if (it.dirty and (it.refresh(self.allocator, self.conn, self.icons) catch false)) self.changed = true;
        }
        const open = if (self.open_menu) |*open| open else return;
        if (!open.stale) return;
        open.stale = false;
        const it = self.findById(open.item_id) orelse return self.closeMenu();
        self.loadMenu(it, false);
    }

    /// Become a host of another program's watcher and take over its list.
    fn joinWatcher(self: *Host) void {
        if (dbus.call(self.conn, 500, watcher.address, watcher.interface, "RegisterStatusNotifierHost", .{self.name})) |reply| {
            c.dbus_message_unref(reply);
        }
        const reply = dbus.call(self.conn, 500, watcher.address, c.DBUS_INTERFACE_PROPERTIES, "Get", .{
            watcher.interface,
            "RegisteredStatusNotifierItems",
        }) orelse return;
        defer c.dbus_message_unref(reply);
        var args: dbus.Iter = .init(reply);
        var variant = args.enter(c.DBUS_TYPE_VARIANT) orelse return;
        var list = variant.enter(c.DBUS_TYPE_ARRAY) orelse return;
        while (list.string()) |id| : (list.next()) self.addItem(id);
    }

    fn addItem(self: *Host, id: []const u8) void {
        const service, const path = item.splitId(id, "") orelse return;
        if (self.find(service, path)) |it| {
            it.dirty = true;
            return;
        }
        var it = Item.init(self.allocator, self.conn, id) catch return;
        self.items.append(self.allocator, it) catch it.deinit();
    }

    fn find(self: *Host, bus_name: []const u8, path: []const u8) ?*Item {
        for (self.items.items) |*it| {
            if (std.mem.eql(u8, it.at.path, path) and it.belongsTo(bus_name)) return it;
        }
        return null;
    }

    fn findById(self: *Host, id: []const u8) ?*Item {
        for (self.items.items) |*it| if (std.mem.eql(u8, it.id, id)) return it;
        return null;
    }

    /// Remove the items of a bus name; with `path`, only the one there.
    fn removeItems(self: *Host, bus_name: []const u8, path: ?[]const u8) void {
        var i: usize = 0;
        while (i < self.items.items.len) {
            const it = &self.items.items[i];
            if (it.belongsTo(bus_name) and (path == null or std.mem.eql(u8, it.at.path, path.?))) {
                var removed = self.items.orderedRemove(i);
                removed.deinit();
                self.changed = true;
            } else i += 1;
        }
    }

    pub fn handleMessage(self: *Host, msg: dbus.Message) void {
        const path = std.mem.span(c.dbus_message_get_path(msg) orelse return);
        switch (c.dbus_message_get_type(msg)) {
            c.DBUS_MESSAGE_TYPE_METHOD_CALL => if (std.mem.eql(u8, path, watcher.address.path)) {
                if (self.watcher.handleCall(msg)) |id| self.addItem(id);
            },
            c.DBUS_MESSAGE_TYPE_SIGNAL => self.handleSignal(msg, path),
            else => {},
        }
    }

    fn handleSignal(self: *Host, msg: dbus.Message, path: []const u8) void {
        const sender = std.mem.span(c.dbus_message_get_sender(msg) orelse return);
        const iface = std.mem.span(c.dbus_message_get_interface(msg) orelse return);

        if (isSignal(msg, c.DBUS_INTERFACE_DBUS, "NameOwnerChanged")) {
            var args: dbus.Iter = .init(msg);
            const name = args.string() orelse return;
            args.next();
            const old_owner = args.string() orelse return;
            args.next();
            const new_owner = args.string() orelse return;
            if (new_owner.len == 0) {
                for ([_][]const u8{ name, old_owner }) |gone| {
                    self.removeItems(gone, null);
                    self.watcher.remove(gone);
                }
            } else if (!self.watcher.active and std.mem.eql(u8, name, watcher.name)) {
                self.joinWatcher();
            }
        } else if (isSignal(msg, c.DBUS_INTERFACE_DBUS, "NameAcquired")) {
            if (!std.mem.eql(u8, dbus.stringArg(msg) orelse "", watcher.name)) return;
            self.watcher.active = true;
            self.watcher.addHost(self.name);
            for (self.items.items) |it| _ = self.watcher.addItem(it.at.dest, it.at.path) catch continue;
        } else if (isSignal(msg, c.DBUS_INTERFACE_DBUS, "NameLost")) {
            if (std.mem.eql(u8, dbus.stringArg(msg) orelse "", watcher.name)) self.watcher.active = false;
        } else if (std.mem.eql(u8, iface, watcher.interface)) {
            // Those of another watcher.
            if (self.watcher.active) return;
            const id = dbus.stringArg(msg) orelse return;
            if (isSignal(msg, watcher.interface, "StatusNotifierItemRegistered")) {
                self.addItem(id);
            } else if (isSignal(msg, watcher.interface, "StatusNotifierItemUnregistered")) {
                const service, const item_path = item.splitId(id, "") orelse return;
                self.removeItems(service, item_path);
            }
        } else if (std.mem.eql(u8, iface, menu.interface)) {
            const open = if (self.open_menu) |*open| open else return;
            const it = self.findById(open.item_id) orelse return;
            if (std.mem.eql(u8, it.owner, sender) and std.mem.eql(u8, it.shown.menu_path, path)) open.stale = true;
        } else if (std.mem.eql(u8, iface, item.interface)) {
            // NewTitle, NewIcon, NewStatus and so on.
            if (self.find(sender, path)) |it| it.dirty = true;
        }
    }

    pub fn run(self: *Host, command: Command) void {
        if (command.kind == .menu_close) return self.closeMenu();
        const it = self.findById(command.id) orelse return;
        const zero: i32 = 0;
        switch (command.kind) {
            .activate => if (it.shown.menu_only) self.loadMenu(it, true) else self.activate(it),
            .secondary => dbus.notify(self.conn, it.at, item.interface, "SecondaryActivate", .{ zero, zero }),
            .scroll => dbus.notify(self.conn, it.at, item.interface, "Scroll", .{ command.delta, "vertical" }),
            .menu => self.loadMenu(it, true),
            .menu_close => unreachable,
            .menu_click => {
                const at = it.menuAddress() orelse return;
                var scratch: std.heap.ArenaAllocator = .init(self.allocator);
                defer scratch.deinit();
                menu.click(scratch.allocator(), self.conn, self.icons, at, command.entry, command.path) catch {};
            },
        }
    }

    /// Items with no Activate method (nm-applet and other AppIndicators) open their menu instead.
    fn activate(self: *Host, it: *Item) void {
        const zero: i32 = 0;
        const msg = dbus.methodCall(it.at, item.interface, "Activate", .{ zero, zero }) orelse return;
        defer c.dbus_message_unref(msg);
        var sent: ?*c.DBusPendingCall = null;
        _ = c.dbus_connection_send_with_reply(self.conn, msg, &sent, 500);
        const pending = sent orelse return;
        defer c.dbus_pending_call_unref(pending);
        c.dbus_pending_call_block(pending);
        const reply = c.dbus_pending_call_steal_reply(pending) orelse return;
        defer c.dbus_message_unref(reply);
        if (c.dbus_message_is_error(reply, c.DBUS_ERROR_UNKNOWN_METHOD) != 0) self.loadMenu(it, true);
    }

    /// Show the item's menu in place of the open one, which stays if the item has none.
    fn loadMenu(self: *Host, it: *const Item, opening: bool) void {
        const at = it.menuAddress() orelse return;
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        const entries = menu.load(arena.allocator(), self.conn, self.icons, at, opening) catch null;
        const id = arena.allocator().dupe(u8, it.id) catch null;
        if (entries == null or id == null) return arena.deinit();
        self.closeMenu();
        self.open_menu = .{ .arena = arena, .item_id = id.?, .entries = entries.? };
        self.changed = true;
    }

    fn closeMenu(self: *Host) void {
        const open = self.open_menu orelse return;
        open.arena.deinit();
        self.open_menu = null;
        self.changed = true;
    }

    pub fn writeJson(self: *const Host, s: *std.json.Stringify) !void {
        try s.beginArray();
        for (self.items.items) |it| {
            if (!it.loaded) continue;
            const open = if (self.open_menu) |open| std.mem.eql(u8, open.item_id, it.id) else false;
            try s.write(.{
                .id = it.id,
                .title = it.shown.title,
                .tooltip = it.shown.tooltip,
                .icon = it.shown.icon,
                .status = it.shown.status,
                .menuOnly = it.shown.menu_only,
                .hasMenu = it.shown.menu_path.len > 0,
                .menu = if (open) self.open_menu.?.entries else null,
            });
        }
        try s.endArray();
    }
};

fn isSignal(msg: dbus.Message, iface: [*:0]const u8, member: [*:0]const u8) bool {
    return c.dbus_message_is_signal(msg, iface, member) != 0;
}

test "writeJson writes what the page expects" {
    const alloc = std.testing.allocator;
    var host: Host = .{
        .allocator = alloc,
        .icons = undefined,
        .conn = undefined,
        .name = try alloc.dupeSentinel(u8, "host", 0),
        .watcher = .{ .allocator = alloc, .conn = undefined },
    };
    defer host.deinit();
    const it: Item = .{
        .arena = .init(alloc),
        .id = ":1.42/org/example/sni",
        .at = .{ .dest = ":1.42", .path = "/org/example/sni" },
        .owner = ":1.42",
        .shown_arena = .init(alloc),
        .shown = .{ .title = "Example", .tooltip = "Example — Ready", .icon = "data:,", .status = .NeedsAttention, .menu_only = true },
        .loaded = true,
    };
    try host.items.append(alloc, it);

    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    var s: std.json.Stringify = .{ .writer = &out.writer };
    try host.writeJson(&s);
    try std.testing.expectEqualStrings(
        \\[{"id":":1.42/org/example/sni","title":"Example","tooltip":"Example — Ready","icon":"data:,","status":"NeedsAttention","menuOnly":true,"hasMenu":false,"menu":null}]
    , out.written());
}
