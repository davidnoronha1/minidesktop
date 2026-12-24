//! One application's tray item (`org.kde.StatusNotifierItem`): where it is and what it shows.

const std = @import("std");
const Allocator = std.mem.Allocator;
const dbus = @import("dbus.zig");
const Icons = @import("../icons.zig").Icons;
const icon = @import("icon.zig");
const c = dbus.c;

pub const interface = "org.kde.StatusNotifierItem";
const default_path = "/StatusNotifierItem";

/// Named as on the bus and in the JSON.
pub const Status = enum { Active, Passive, NeedsAttention };

pub const Item = struct {
    /// Holds `id`, `at` and `owner`.
    arena: std.heap.ArenaAllocator,
    /// As registered: a bus name, with the path if it isn't the default one.
    id: []const u8,
    at: dbus.Address,
    /// The unique name behind `at.dest`, which signals come from.
    owner: []const u8,

    /// Holds `shown`.
    shown_arena: std.heap.ArenaAllocator,
    shown: Shown = .{},
    loaded: bool = false,
    /// It has changed since `shown` was read.
    dirty: bool = true,

    const Shown = struct {
        title: []const u8 = "",
        tooltip: []const u8 = "",
        status: Status = .Active,
        /// A `data:` URL.
        icon: ?[]const u8 = null,
        /// A click should open the menu.
        menu_only: bool = false,
        /// Empty without a menu.
        menu_path: [:0]const u8 = "",
    };

    /// `id` is a bus name with an optional path. Fails if it is neither.
    pub fn init(gpa: Allocator, conn: dbus.Connection, id: []const u8) !Item {
        const service, const path = splitId(id, "") orelse return error.InvalidId;
        var arena: std.heap.ArenaAllocator = .init(gpa);
        errdefer arena.deinit();
        const a = arena.allocator();
        const at: dbus.Address = .{ .dest = try a.dupeSentinel(u8, service, 0), .path = try a.dupeSentinel(u8, path, 0) };
        // libdbus ends the whole program when asked to send to an address that isn't one.
        if (c.dbus_validate_bus_name(at.dest, null) == 0 or c.dbus_validate_path(at.path, null) == 0) return error.InvalidId;
        return .{
            .id = try a.dupe(u8, id),
            .at = at,
            .owner = try nameOwner(a, conn, at.dest),
            // Last, because the others allocate from it.
            .arena = arena,
            .shown_arena = .init(gpa),
        };
    }

    pub fn deinit(self: *Item) void {
        self.arena.deinit();
        self.shown_arena.deinit();
    }

    pub fn belongsTo(self: *const Item, bus_name: []const u8) bool {
        return std.mem.eql(u8, self.at.dest, bus_name) or std.mem.eql(u8, self.owner, bus_name);
    }

    pub fn menuAddress(self: *const Item) ?dbus.Address {
        if (self.shown.menu_path.len == 0) return null;
        return .{ .dest = self.at.dest, .path = self.shown.menu_path };
    }

    /// Read again what it shows. True if that changed.
    pub fn refresh(self: *Item, gpa: Allocator, conn: dbus.Connection, icons: *const Icons) !bool {
        self.dirty = false;
        // The icon search leaves much behind, so only the result goes into an arena that stays.
        var scratch: std.heap.ArenaAllocator = .init(gpa);
        defer scratch.deinit();
        const new = try self.read(scratch.allocator(), conn, icons);

        const old = self.shown;
        const same_icon = if (old.icon == null or new.icon == null)
            old.icon == null and new.icon == null
        else
            std.mem.eql(u8, old.icon.?, new.icon.?);
        if (self.loaded and same_icon and old.status == new.status and old.menu_only == new.menu_only and
            std.mem.eql(u8, old.title, new.title) and std.mem.eql(u8, old.tooltip, new.tooltip) and
            std.mem.eql(u8, old.menu_path, new.menu_path)) return false;

        var arena: std.heap.ArenaAllocator = .init(gpa);
        errdefer arena.deinit();
        const a = arena.allocator();
        const kept: Shown = .{
            .icon = if (new.icon) |url| try a.dupe(u8, url) else null,
            .title = try a.dupe(u8, new.title),
            .tooltip = try a.dupe(u8, new.tooltip),
            .status = new.status,
            .menu_only = new.menu_only,
            .menu_path = try a.dupeSentinel(u8, new.menu_path, 0),
        };
        self.shown_arena.deinit();
        self.shown_arena = arena;
        self.shown = kept;
        self.loaded = true;
        return true;
    }

    fn read(self: *const Item, scratch: Allocator, conn: dbus.Connection, icons: *const Icons) !Shown {
        var props: Props = .{
            .title = self.shown.title,
            .status = self.shown.status,
            .menu_only = self.shown.menu_only,
            .menu_path = self.shown.menu_path,
        };
        // `props` borrows from these.
        const names = comptime std.enums.values(Property);
        var replies: [names.len + 1]?dbus.Message = @splat(null);
        defer for (replies) |reply| if (reply) |msg| c.dbus_message_unref(msg);

        var got_any = false;
        replies[names.len] = dbus.call(conn, 500, self.at, c.DBUS_INTERFACE_PROPERTIES, "GetAll", .{interface});
        if (replies[names.len]) |reply| {
            var args: dbus.Iter = .init(reply);
            if (args.enter(c.DBUS_TYPE_ARRAY)) |inside| {
                var dict = inside;
                while (dict.property()) |entry| {
                    const key, var value = entry;
                    got_any = true;
                    if (std.meta.stringToEnum(Property, key)) |property| props.set(property, &value);
                }
            }
        }
        // Some only answer for one property at a time.
        if (!got_any) for (names, replies[0..names.len]) |property, *reply| {
            reply.* = dbus.call(conn, 300, self.at, c.DBUS_INTERFACE_PROPERTIES, "Get", .{ interface, @tagName(property) });
            var args: dbus.Iter = .init(reply.* orelse continue);
            var value = args.enter(c.DBUS_TYPE_VARIANT) orelse continue;
            props.set(property, &value);
        };

        return .{
            .title = try scratch.dupe(u8, props.title),
            .tooltip = try scratch.dupe(u8, try tooltipText(scratch, props.tooltip_title, props.tooltip_text)),
            .status = props.status,
            .icon = props.iconUrl(scratch, icons),
            .menu_only = props.menu_only,
            .menu_path = try scratch.dupeSentinel(u8, props.menu_path, 0),
        };
    }
};

/// Named as on the bus.
const Property = enum {
    Title,
    ToolTip,
    Status,
    IconName,
    IconThemePath,
    IconPixmap,
    AttentionIconName,
    AttentionIconPixmap,
    ItemIsMenu,
    Menu,
};

const Props = struct {
    title: []const u8,
    tooltip_title: []const u8 = "",
    tooltip_text: []const u8 = "",
    status: Status,
    icon_name: []const u8 = "",
    icon_theme_path: []const u8 = "",
    icon_pixmap: ?icon.Pixmap = null,
    attention_icon_name: []const u8 = "",
    attention_pixmap: ?icon.Pixmap = null,
    menu_only: bool,
    menu_path: [:0]const u8,

    /// A value of the wrong type changes nothing.
    fn set(self: *Props, property: Property, value: *dbus.Iter) void {
        switch (property) {
            .Title => self.title = value.string() orelse return,
            .ToolTip => {
                // (icon name, icon pixmaps, title, text)
                var fields = value.enter(c.DBUS_TYPE_STRUCT) orelse return;
                fields.next();
                fields.next();
                self.tooltip_title = fields.string() orelse "";
                fields.next();
                self.tooltip_text = fields.string() orelse "";
            },
            .Status => self.status = std.meta.stringToEnum(Status, value.string() orelse return) orelse .Active,
            .IconName => self.icon_name = value.string() orelse return,
            .IconThemePath => self.icon_theme_path = value.string() orelse return,
            .IconPixmap => self.icon_pixmap = .best(value),
            .AttentionIconName => self.attention_icon_name = value.string() orelse return,
            .AttentionIconPixmap => self.attention_pixmap = .best(value),
            .ItemIsMenu => self.menu_only = value.boolean() orelse return,
            .Menu => {
                const path = value.string() orelse return;
                self.menu_path = if (c.dbus_validate_path(path, null) != 0) path else "";
            },
        }
    }

    fn iconUrl(self: *const Props, allocator: Allocator, icons: *const Icons) ?[]u8 {
        if (self.status == .NeedsAttention) {
            if (icons.find(allocator, self.attention_icon_name, self.icon_theme_path)) |url| return url;
            if (self.attention_pixmap) |pixmap| if (pixmap.dataUrl(allocator)) |url| return url else |_| {};
        }
        if (icons.find(allocator, self.icon_name, self.icon_theme_path)) |url| return url;
        return if (self.icon_pixmap) |pixmap| pixmap.dataUrl(allocator) catch null else null;
    }
};

/// The bus name and path in what an application registered. Only a path means that `sender` has it.
pub fn splitId(raw: []const u8, sender: []const u8) ?struct { []const u8, []const u8 } {
    if (raw.len == 0) return null;
    const slash = std.mem.indexOfScalar(u8, raw, '/') orelse raw.len;
    const service = if (slash == 0) sender else raw[0..slash];
    if (service.len == 0) return null;
    return .{ service, if (slash < raw.len) raw[slash..] else default_path };
}

/// The unique name of the connection that has `name`; `name` itself if that can't be found out.
fn nameOwner(allocator: Allocator, conn: dbus.Connection, name: [:0]const u8) ![]const u8 {
    if (name[0] == ':') return name;
    const bus: dbus.Address = .{ .dest = c.DBUS_SERVICE_DBUS, .path = c.DBUS_PATH_DBUS };
    const reply = dbus.call(conn, 300, bus, c.DBUS_INTERFACE_DBUS, "GetNameOwner", .{name}) orelse return name;
    defer c.dbus_message_unref(reply);
    return allocator.dupe(u8, dbus.stringArg(reply) orelse return name);
}

fn tooltipText(allocator: Allocator, title: []const u8, text: []const u8) ![]const u8 {
    const a = std.mem.trim(u8, title, " \t\r\n");
    const b = std.mem.trim(u8, text, " \t\r\n");
    if (a.len == 0) return b;
    if (b.len == 0 or std.mem.eql(u8, a, b)) return a;
    return std.fmt.allocPrint(allocator, "{s} — {s}", .{ a, b });
}

test "splitId handles a bus name, a name with a path, and a path" {
    const Case = struct { []const u8, []const u8, []const u8, []const u8 };
    for ([_]Case{
        .{ ":1.1399/org/blueman/sni", "", ":1.1399", "/org/blueman/sni" },
        .{ "/org/custom/Item", ":1.42", ":1.42", "/org/custom/Item" },
        .{ "org.kde.StatusNotifierItem-99-1", "", "org.kde.StatusNotifierItem-99-1", "/StatusNotifierItem" },
    }) |case| {
        const raw, const sender, const service, const path = case;
        const found_service, const found_path = splitId(raw, sender).?;
        try std.testing.expectEqualStrings(service, found_service);
        try std.testing.expectEqualStrings(path, found_path);
    }
    try std.testing.expectEqual(null, splitId("", ":1.42"));
    try std.testing.expectEqual(null, splitId("/no/sender", ""));
}

test "tooltipText combines title and text" {
    for ([_][3][]const u8{
        .{ "Bluetooth Active", "CMF Buds 30%", "Bluetooth Active — CMF Buds 30%" },
        .{ "Network", "Network", "Network" },
        .{ "Network", "   ", "Network" },
        .{ "", "\n", "" },
    }) |case| {
        const text = try tooltipText(std.testing.allocator, case[0], case[1]);
        defer if (std.mem.indexOf(u8, text, "—") != null) std.testing.allocator.free(text);
        try std.testing.expectEqualStrings(case[2], text);
    }
}
