//! StatusNotifierItem (system tray) client & fallback watcher over session D-Bus.
//! Loads `libdbus-1.so.3` at runtime; if unavailable, the tray stays empty.

const std = @import("std");
const Allocator = std.mem.Allocator;
const mod = @This();

// ---------------------------------------------------------------------------
// Public API (matches bar-common.md contract)
// ---------------------------------------------------------------------------

pub const Kind = enum { activate, secondary, menu, scroll };

pub const Status = enum {
    active,
    passive,
    needs_attention,

    pub fn toString(self: Status) []const u8 {
        return switch (self) {
            .active => "Active",
            .passive => "Passive",
            .needs_attention => "NeedsAttention",
        };
    }

    pub fn parse(s: []const u8) Status {
        if (std.mem.eql(u8, s, "Passive")) return .passive;
        if (std.mem.eql(u8, s, "NeedsAttention")) return .needs_attention;
        return .active;
    }
};

pub const Tray = struct {
    allocator: Allocator,
    io: std.Io,
    on_change: *const fn (ctx: ?*anyopaque) void,
    ctx: ?*anyopaque,

    wake_r: std.posix.fd_t,
    wake_w: std.posix.fd_t,

    state_mutex: std.Io.Mutex = std.Io.Mutex.init,
    snapshot: []SnapshotItem = &.{},

    cmd_mutex: std.Io.Mutex = std.Io.Mutex.init,
    cmds: std.ArrayList(Command) = .empty,
    stop_requested: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

    menu_mutex: std.Io.Mutex = std.Io.Mutex.init,
    menu_workers: std.ArrayList(*MenuWorker) = .empty,

    thread: ?std.Thread = null,

    pub const create = mod.create;

    pub fn writeJson(self: *Tray, s: *std.json.Stringify) !void {
        return mod.writeJson(self, s);
    }

    pub fn action(self: *Tray, kind: Kind, id: []const u8, delta: i32) void {
        mod.action(self, kind, id, delta);
    }

    pub fn destroy(self: *Tray) void {
        mod.destroy(self);
    }
};

pub fn create(
    allocator: Allocator,
    io: std.Io,
    on_change: *const fn (ctx: ?*anyopaque) void,
    ctx: ?*anyopaque,
) !*Tray {
    var fds: [2]std.posix.fd_t = .{ -1, -1 };
    if (c_pipe2(&fds, O_NONBLOCK | O_CLOEXEC) != 0) return error.PipeFailed;
    errdefer {
        _ = std.c.close(fds[0]);
        _ = std.c.close(fds[1]);
    }

    const self = try allocator.create(Tray);
    errdefer allocator.destroy(self);
    self.* = .{
        .allocator = allocator,
        .io = io,
        .on_change = on_change,
        .ctx = ctx,
        .wake_r = fds[0],
        .wake_w = fds[1],
    };

    self.thread = try std.Thread.spawn(.{}, dbusThreadMain, .{self});
    return self;
}

pub fn writeJson(self: *Tray, s: *std.json.Stringify) !void {
    self.state_mutex.lock(self.io) catch return;
    defer self.state_mutex.unlock(self.io);

    try s.beginArray();
    for (self.snapshot) |item| {
        try s.beginObject();
        try s.objectField("id");
        try s.write(item.id);
        try s.objectField("title");
        try s.write(item.title);
        try s.objectField("tooltip");
        try s.write(item.tooltip);
        try s.objectField("icon");
        if (item.icon) |ic| {
            try s.write(ic);
        } else {
            try s.write(null);
        }
        try s.objectField("status");
        try s.write(item.status.toString());
        try s.objectField("menuOnly");
        try s.write(item.menu_only);
        try s.endObject();
    }
    try s.endArray();
}

pub fn action(self: *Tray, kind: Kind, id: []const u8, delta: i32) void {
    if (self.stop_requested.load(.acquire)) return;
    const id_copy = self.allocator.dupe(u8, id) catch return;
    self.cmd_mutex.lock(self.io) catch {
        self.allocator.free(id_copy);
        return;
    };
    self.cmds.append(self.allocator, .{ .user = .{
        .kind = kind,
        .id = id_copy,
        .delta = delta,
    } }) catch {
        self.cmd_mutex.unlock(self.io);
        self.allocator.free(id_copy);
        return;
    };
    self.cmd_mutex.unlock(self.io);
    wakeLoop(self.wake_w);
}

pub fn destroy(self: *Tray) void {
    self.stop_requested.store(true, .release);
    wakeLoop(self.wake_w);

    if (self.thread) |t| {
        t.join();
        self.thread = null;
    }

    // Terminate any fuzzel menu processes we spawned and join their worker threads.
    while (true) {
        self.menu_mutex.lock(self.io) catch break;
        const worker = self.menu_workers.pop();
        if (worker) |w| {
            const pid = w.child_pid.load(.acquire);
            if (pid > 0) _ = std.c.kill(pid, @fromBackingInt(@intCast(15))); // SIGTERM
        }
        self.menu_mutex.unlock(self.io);
        const w = worker orelse break;
        if (w.thread) |t| t.join();
        w.deinit(self.allocator);
        self.allocator.destroy(w);
    }
    self.menu_workers.deinit(self.allocator);

    freeSnapshot(self.allocator, self.snapshot);
    self.snapshot = &.{};

    for (self.cmds.items) |*cmd| cmd.deinit(self.allocator);
    self.cmds.deinit(self.allocator);

    _ = std.c.close(self.wake_r);
    _ = std.c.close(self.wake_w);
    self.allocator.destroy(self);
}

// ---------------------------------------------------------------------------
// Internal types & C helpers
// ---------------------------------------------------------------------------

const O_NONBLOCK: c_int = 0o4000;
const O_CLOEXEC: c_int = 0o2000000;
const POLLIN: i16 = 0x0001;
const POLLERR: i16 = 0x0008;
const POLLHUP: i16 = 0x0010;

extern "c" fn pipe2(fds: *[2]std.posix.fd_t, flags: c_int) c_int;
extern "c" fn dup2(oldfd: c_int, newfd: c_int) c_int;
extern "c" fn execvp(file: [*:0]const u8, argv: [*:null]const ?[*:0]const u8) c_int;
extern "c" fn _exit(status: c_int) noreturn;
extern "c" fn getpid() std.posix.pid_t;

fn c_pipe2(fds: *[2]std.posix.fd_t, flags: c_int) c_int {
    return pipe2(fds, flags);
}

fn dupeZ(allocator: Allocator, s: []const u8) ![:0]u8 {
    return allocator.dupeSentinel(u8, s, 0);
}

fn wakeLoop(fd: std.posix.fd_t) void {
    const b: [1]u8 = .{1};
    _ = std.c.write(fd, &b, 1);
}

fn drainWake(fd: std.posix.fd_t) void {
    var buf: [64]u8 = undefined;
    while (true) {
        const n = std.c.read(fd, &buf, buf.len);
        if (n <= 0) break;
    }
}

const SnapshotItem = struct {
    id: []u8,
    title: []u8,
    tooltip: []u8,
    icon: ?[]u8,
    status: Status,
    menu_only: bool,

    fn deinit(self: *SnapshotItem, allocator: Allocator) void {
        allocator.free(self.id);
        allocator.free(self.title);
        allocator.free(self.tooltip);
        if (self.icon) |ic| allocator.free(ic);
    }
};

fn freeSnapshot(allocator: Allocator, items: []SnapshotItem) void {
    for (items) |*it| it.deinit(allocator);
    if (items.len > 0) allocator.free(items);
}

const Command = union(enum) {
    user: struct {
        kind: Kind,
        id: []u8,
        delta: i32,
    },
    menu_click: struct {
        service: []u8,
        menu_path: []u8,
        menu_id: i32,
        label_path: []u8,
    },

    fn deinit(self: *Command, allocator: Allocator) void {
        switch (self.*) {
            .user => |u| allocator.free(u.id),
            .menu_click => |m| {
                allocator.free(m.service);
                allocator.free(m.menu_path);
                allocator.free(m.label_path);
            },
        }
    }
};

const MenuEntry = struct {
    menu_id: i32,
    line: []u8,
    /// Labels from the top of the menu down to this entry; empty if choosing it does nothing.
    label_path: []u8,
    separator: bool = false,

    fn deinit(self: *MenuEntry, allocator: Allocator) void {
        allocator.free(self.line);
        allocator.free(self.label_path);
    }
};

const separator_line = "────────";

fn freeEntries(allocator: Allocator, entries: *std.ArrayList(MenuEntry)) void {
    for (entries.items) |*e| e.deinit(allocator);
    entries.deinit(allocator);
}

/// Hidden entries leave separators at either end or next to each other; drop those, as GTK does.
fn tidySeparators(allocator: Allocator, entries: *std.ArrayList(MenuEntry)) void {
    var kept: usize = 0;
    for (entries.items) |*e| {
        if (e.separator and (kept == 0 or entries.items[kept - 1].separator)) {
            e.deinit(allocator);
            continue;
        }
        entries.items[kept] = e.*;
        kept += 1;
    }
    if (kept > 0 and entries.items[kept - 1].separator) {
        kept -= 1;
        entries.items[kept].deinit(allocator);
    }
    entries.shrinkRetainingCapacity(kept);
}

/// Applications renumber entries when they rebuild a menu (nm-applet does so while it is
/// open), so find the chosen entry again in a fresh layout. Null if it is gone.
fn resolveMenuId(entries: []const MenuEntry, menu_id: i32, label_path: []const u8) ?i32 {
    var found: ?i32 = null;
    for (entries) |e| {
        if (!std.mem.eql(u8, e.label_path, label_path)) continue;
        if (e.menu_id == menu_id) return menu_id;
        if (found == null) found = e.menu_id;
    }
    return found;
}

const MenuWorker = struct {
    tray: *Tray,
    service: []u8,
    menu_path: []u8,
    prompt: []u8,
    entries: []MenuEntry,
    child_pid: std.atomic.Value(std.posix.pid_t) = std.atomic.Value(std.posix.pid_t).init(0),
    done: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    thread: ?std.Thread = null,

    fn deinit(self: *MenuWorker, allocator: Allocator) void {
        allocator.free(self.service);
        allocator.free(self.menu_path);
        allocator.free(self.prompt);
        for (self.entries) |*e| e.deinit(allocator);
        if (self.entries.len > 0) allocator.free(self.entries);
    }
};

// ---------------------------------------------------------------------------
// Runtime libdbus-1.so.3 bindings
// ---------------------------------------------------------------------------

const DBusConnection = opaque {};
const DBusMessage = opaque {};
const DBusPendingCall = opaque {};

const DBusError = extern struct {
    name: ?[*:0]const u8 = null,
    message: ?[*:0]const u8 = null,
    dummy1: u32 = 0,
    padding1: ?*anyopaque = null,
};

const DBusMessageIter = extern struct {
    dummy1: ?*anyopaque = null,
    dummy2: ?*anyopaque = null,
    dummy3: u32 = 0,
    dummy4: c_int = 0,
    dummy5: c_int = 0,
    dummy6: c_int = 0,
    dummy7: c_int = 0,
    dummy8: c_int = 0,
    dummy9: c_int = 0,
    dummy10: c_int = 0,
    dummy11: c_int = 0,
    pad1: c_int = 0,
    pad2: ?*anyopaque = null,
    pad3: ?*anyopaque = null,
    // Extra safety margin against ABI variance across minor libdbus builds.
    extra1: ?*anyopaque = null,
    extra2: ?*anyopaque = null,
};

const DBUS_BUS_SESSION: c_int = 0;
const DBUS_MESSAGE_TYPE_METHOD_CALL: c_int = 1;
const DBUS_MESSAGE_TYPE_SIGNAL: c_int = 4;

const DBUS_REQUEST_NAME_REPLY_PRIMARY_OWNER: c_int = 1;
const DBUS_REQUEST_NAME_REPLY_ALREADY_OWNER: c_int = 4;

const DBUS_TYPE_INVALID: c_int = 0;
const DBUS_TYPE_BOOLEAN: c_int = 'b';
const DBUS_TYPE_INT32: c_int = 'i';
const DBUS_TYPE_UINT32: c_int = 'u';
const DBUS_TYPE_STRING: c_int = 's';
const DBUS_TYPE_OBJECT_PATH: c_int = 'o';
const DBUS_TYPE_ARRAY: c_int = 'a';
const DBUS_TYPE_VARIANT: c_int = 'v';
const DBUS_TYPE_STRUCT: c_int = 'r';
const DBUS_TYPE_DICT_ENTRY: c_int = 'e';

const DbusFns = struct {
    dbus_error_init: *const fn (*DBusError) callconv(.c) void,
    dbus_error_free: *const fn (*DBusError) callconv(.c) void,
    dbus_error_is_set: *const fn (*const DBusError) callconv(.c) u32,

    dbus_threads_init_default: *const fn () callconv(.c) u32,
    dbus_free: *const fn (?*anyopaque) callconv(.c) void,

    dbus_bus_get_private: *const fn (c_int, *DBusError) callconv(.c) ?*DBusConnection,
    dbus_bus_request_name: *const fn (*DBusConnection, [*:0]const u8, u32, *DBusError) callconv(.c) c_int,
    dbus_bus_add_match: *const fn (*DBusConnection, [*:0]const u8, *DBusError) callconv(.c) void,
    dbus_bus_get_unique_name: *const fn (*DBusConnection) callconv(.c) ?[*:0]const u8,

    dbus_connection_set_exit_on_disconnect: *const fn (*DBusConnection, u32) callconv(.c) void,
    dbus_connection_get_unix_fd: *const fn (*DBusConnection, *c_int) callconv(.c) u32,
    dbus_connection_get_dispatch_status: *const fn (*DBusConnection) callconv(.c) c_int,
    dbus_connection_get_is_connected: *const fn (*DBusConnection) callconv(.c) u32,
    dbus_connection_has_messages_to_send: *const fn (*DBusConnection) callconv(.c) u32,
    dbus_connection_read_write: *const fn (*DBusConnection, c_int) callconv(.c) u32,
    dbus_connection_pop_message: *const fn (*DBusConnection) callconv(.c) ?*DBusMessage,
    dbus_connection_send: *const fn (*DBusConnection, *DBusMessage, ?*u32) callconv(.c) u32,
    dbus_connection_send_with_reply_and_block: *const fn (*DBusConnection, *DBusMessage, c_int, *DBusError) callconv(.c) ?*DBusMessage,
    dbus_connection_flush: *const fn (*DBusConnection) callconv(.c) void,
    dbus_connection_close: *const fn (*DBusConnection) callconv(.c) void,
    dbus_connection_unref: *const fn (*DBusConnection) callconv(.c) void,

    dbus_message_new_method_call: *const fn (?[*:0]const u8, [*:0]const u8, ?[*:0]const u8, [*:0]const u8) callconv(.c) ?*DBusMessage,
    dbus_message_new_method_return: *const fn (*DBusMessage) callconv(.c) ?*DBusMessage,
    dbus_message_new_error: *const fn (*DBusMessage, [*:0]const u8, ?[*:0]const u8) callconv(.c) ?*DBusMessage,
    dbus_message_new_signal: *const fn ([*:0]const u8, [*:0]const u8, [*:0]const u8) callconv(.c) ?*DBusMessage,
    dbus_message_unref: *const fn (*DBusMessage) callconv(.c) void,
    dbus_message_get_type: *const fn (*DBusMessage) callconv(.c) c_int,
    dbus_message_get_interface: *const fn (*DBusMessage) callconv(.c) ?[*:0]const u8,
    dbus_message_get_member: *const fn (*DBusMessage) callconv(.c) ?[*:0]const u8,
    dbus_message_get_path: *const fn (*DBusMessage) callconv(.c) ?[*:0]const u8,
    dbus_message_get_sender: *const fn (*DBusMessage) callconv(.c) ?[*:0]const u8,
    dbus_message_get_no_reply: *const fn (*DBusMessage) callconv(.c) u32,
    dbus_message_set_no_reply: *const fn (*DBusMessage, u32) callconv(.c) void,
    dbus_message_is_method_call: *const fn (*DBusMessage, [*:0]const u8, [*:0]const u8) callconv(.c) u32,
    dbus_message_is_signal: *const fn (*DBusMessage, [*:0]const u8, [*:0]const u8) callconv(.c) u32,

    dbus_message_iter_init: *const fn (*DBusMessage, *DBusMessageIter) callconv(.c) u32,
    dbus_message_iter_init_append: *const fn (*DBusMessage, *DBusMessageIter) callconv(.c) void,
    dbus_message_iter_get_arg_type: *const fn (*DBusMessageIter) callconv(.c) c_int,
    dbus_message_iter_get_basic: *const fn (*DBusMessageIter, *anyopaque) callconv(.c) void,
    dbus_message_iter_get_fixed_array: *const fn (*DBusMessageIter, *anyopaque, *c_int) callconv(.c) void,
    dbus_message_iter_recurse: *const fn (*DBusMessageIter, *DBusMessageIter) callconv(.c) void,
    dbus_message_iter_next: *const fn (*DBusMessageIter) callconv(.c) u32,
    dbus_message_iter_append_basic: *const fn (*DBusMessageIter, c_int, *const anyopaque) callconv(.c) u32,
    dbus_message_iter_open_container: *const fn (*DBusMessageIter, c_int, ?[*:0]const u8, *DBusMessageIter) callconv(.c) u32,
    dbus_message_iter_close_container: *const fn (*DBusMessageIter, *DBusMessageIter) callconv(.c) u32,
};

const DbusLib = struct {
    handle: *anyopaque,
    f: DbusFns,

    fn load() ?DbusLib {
        const handle = std.c.dlopen("libdbus-1.so.3", .{ .LAZY = true }) orelse return null;
        var f: DbusFns = undefined;
        inline for (@typeInfo(DbusFns).@"struct".field_names) |name| {
            const ptr = @call(.never_tail, std.c.dlsym, .{ handle, name.ptr }) orelse {
                _ = std.c.dlclose(handle);
                return null;
            };
            @field(f, name) = @ptrCast(@alignCast(ptr));
        }
        return .{ .handle = handle, .f = f };
    }

    fn close(self: *DbusLib) void {
        _ = std.c.dlclose(self.handle);
    }
};

// ---------------------------------------------------------------------------
// D-Bus iterator helpers
// ---------------------------------------------------------------------------

fn iterReadString(d: *const DbusFns, iter: *DBusMessageIter) ?[]const u8 {
    const t = d.dbus_message_iter_get_arg_type(iter);
    if (t != DBUS_TYPE_STRING and t != DBUS_TYPE_OBJECT_PATH) return null;
    var ptr: ?[*:0]const u8 = null;
    d.dbus_message_iter_get_basic(iter, @ptrCast(&ptr));
    if (ptr) |p| return std.mem.span(p);
    return null;
}

fn iterReadBool(d: *const DbusFns, iter: *DBusMessageIter) ?bool {
    if (d.dbus_message_iter_get_arg_type(iter) != DBUS_TYPE_BOOLEAN) return null;
    var b: u32 = 0;
    d.dbus_message_iter_get_basic(iter, @ptrCast(&b));
    return b != 0;
}

fn iterReadI32(d: *const DbusFns, iter: *DBusMessageIter) ?i32 {
    if (d.dbus_message_iter_get_arg_type(iter) != DBUS_TYPE_INT32) return null;
    var v: i32 = 0;
    d.dbus_message_iter_get_basic(iter, @ptrCast(&v));
    return v;
}

fn iterAppendString(d: *const DbusFns, iter: *DBusMessageIter, s_z: [*:0]const u8) bool {
    var p: [*:0]const u8 = s_z;
    return d.dbus_message_iter_append_basic(iter, DBUS_TYPE_STRING, @ptrCast(&p)) != 0;
}

fn iterAppendObjectPath(d: *const DbusFns, iter: *DBusMessageIter, s_z: [*:0]const u8) bool {
    var p: [*:0]const u8 = s_z;
    return d.dbus_message_iter_append_basic(iter, DBUS_TYPE_OBJECT_PATH, @ptrCast(&p)) != 0;
}

fn iterAppendBool(d: *const DbusFns, iter: *DBusMessageIter, val: bool) bool {
    var v: u32 = if (val) 1 else 0;
    return d.dbus_message_iter_append_basic(iter, DBUS_TYPE_BOOLEAN, @ptrCast(&v)) != 0;
}

fn iterAppendI32(d: *const DbusFns, iter: *DBusMessageIter, val: i32) bool {
    var v: i32 = val;
    return d.dbus_message_iter_append_basic(iter, DBUS_TYPE_INT32, @ptrCast(&v)) != 0;
}

fn iterAppendU32(d: *const DbusFns, iter: *DBusMessageIter, val: u32) bool {
    var v: u32 = val;
    return d.dbus_message_iter_append_basic(iter, DBUS_TYPE_UINT32, @ptrCast(&v)) != 0;
}

// ---------------------------------------------------------------------------
// Pure helpers (unit tested below)
// ---------------------------------------------------------------------------

pub const ServiceAndPath = struct {
    service: []const u8,
    path: []const u8,
};

fn parseServiceAndPath(raw: []const u8, sender: []const u8) ?ServiceAndPath {
    if (raw.len == 0) return null;
    if (raw[0] == '/') {
        if (sender.len == 0) return null;
        return .{ .service = sender, .path = raw };
    }
    if (std.mem.indexOfScalar(u8, raw, '/')) |slash| {
        const svc = raw[0..slash];
        const path = raw[slash..];
        if (svc.len == 0 or path.len == 0) return null;
        return .{ .service = svc, .path = path };
    }
    return .{ .service = raw, .path = "/StatusNotifierItem" };
}

fn formatTooltip(allocator: Allocator, title: []const u8, desc: []const u8) ![]u8 {
    const t = std.mem.trim(u8, title, " \t\r\n");
    const d = std.mem.trim(u8, desc, " \t\r\n");
    if (t.len > 0 and d.len > 0) {
        if (std.mem.eql(u8, t, d)) return allocator.dupe(u8, t);
        return std.fmt.allocPrint(allocator, "{s} — {s}", .{ t, d });
    }
    if (t.len > 0) return allocator.dupe(u8, t);
    if (d.len > 0) return allocator.dupe(u8, d);
    return allocator.dupe(u8, "");
}

fn cleanMenuLabel(allocator: Allocator, raw: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var i: usize = 0;
    while (i < raw.len) : (i += 1) {
        const ch = raw[i];
        if (ch == '_') {
            if (i + 1 < raw.len and raw[i + 1] == '_') {
                try out.append(allocator, '_');
                i += 1;
            }
            continue;
        }
        if (ch == '\n' or ch == '\r' or ch == '\t') {
            try out.append(allocator, ' ');
        } else {
            try out.append(allocator, ch);
        }
    }
    const trimmed = std.mem.trim(u8, out.items, " ");
    const res = try allocator.dupe(u8, trimmed);
    out.deinit(allocator);
    return res;
}

fn formatMenuLine(
    allocator: Allocator,
    depth: usize,
    label: []const u8,
    toggle_type: []const u8,
    toggle_state: i32,
    enabled: bool,
    submenu: bool,
) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    var d: usize = 0;
    while (d < depth) : (d += 1) {
        try out.appendSlice(allocator, "  ");
    }

    // fuzzel cannot grey a line out, so disabled entries get a leading dot.
    if (!enabled) try out.appendSlice(allocator, "· ");

    if (std.mem.eql(u8, toggle_type, "checkmark")) {
        const mark: []const u8 = if (toggle_state == 1) "[x] " else if (toggle_state == 0) "[ ] " else "[-] ";
        try out.appendSlice(allocator, mark);
    } else if (std.mem.eql(u8, toggle_type, "radio")) {
        const mark: []const u8 = if (toggle_state == 1) "(*) " else if (toggle_state == 0) "( ) " else "(-) ";
        try out.appendSlice(allocator, mark);
    }

    try out.appendSlice(allocator, label);
    if (submenu) try out.appendSlice(allocator, " ▸");
    return out.toOwnedSlice(allocator);
}

const Pixmap = struct {
    width: i32,
    height: i32,
    data: []u8,
};

fn isValidPixmap(p: Pixmap) bool {
    if (p.width <= 0 or p.height <= 0) return false;
    if (p.width > 512 or p.height > 512) return false;
    const w: usize = @intCast(p.width);
    const h: usize = @intCast(p.height);
    const expected = w * h * 4;
    return p.data.len == expected;
}

fn pickBestPixmap(pixmaps: []const Pixmap) ?usize {
    const target: i32 = 36;
    var best_idx: ?usize = null;
    var best_diff: i32 = std.math.maxInt(i32);
    var best_size: i32 = -1;

    for (pixmaps, 0..) |p, idx| {
        if (!isValidPixmap(p)) continue;
        const size = @max(p.width, p.height);
        const diff = if (size >= target) size - target else target - size;
        if (best_idx == null or diff < best_diff or (diff == best_diff and size > best_size)) {
            best_idx = idx;
            best_diff = diff;
            best_size = size;
        }
    }
    return best_idx;
}

fn crc32(data: []const u8) u32 {
    var crc: u32 = 0xFFFF_FFFF;
    for (data) |byte| {
        crc ^= @as(u32, byte);
        var j: u8 = 0;
        while (j < 8) : (j += 1) {
            if ((crc & 1) != 0) {
                crc = (crc >> 1) ^ 0xEDB8_8320;
            } else {
                crc >>= 1;
            }
        }
    }
    return crc ^ 0xFFFF_FFFF;
}

fn adler32(data: []const u8) u32 {
    const mod_adler: u32 = 65521;
    var a: u32 = 1;
    var b: u32 = 0;
    for (data) |byte| {
        a = (a + byte) % mod_adler;
        b = (b + a) % mod_adler;
    }
    return (b << 16) | a;
}

fn appendU32Be(allocator: Allocator, out: *std.ArrayList(u8), v: u32) !void {
    try out.appendSlice(allocator, &.{
        @truncate(v >> 24),
        @truncate(v >> 16),
        @truncate(v >> 8),
        @truncate(v),
    });
}

fn appendPngChunk(allocator: Allocator, out: *std.ArrayList(u8), chunk_type: *const [4]u8, payload: []const u8) !void {
    try appendU32Be(allocator, out, @intCast(payload.len));
    const crc_start = out.items.len;
    try out.appendSlice(allocator, chunk_type);
    try out.appendSlice(allocator, payload);
    const c = crc32(out.items[crc_start..]);
    try appendU32Be(allocator, out, c);
}

fn encodeBase64DataUrl(allocator: Allocator, mime: []const u8, raw: []const u8) ![]u8 {
    const prefix_len = "data:".len + mime.len + ";base64,".len;
    const enc = std.base64.standard.Encoder;
    const b64_len = enc.calcSize(raw.len);
    const buf = try allocator.alloc(u8, prefix_len + b64_len);
    var pos: usize = 0;
    @memcpy(buf[pos .. pos + "data:".len], "data:");
    pos += "data:".len;
    @memcpy(buf[pos .. pos + mime.len], mime);
    pos += mime.len;
    @memcpy(buf[pos .. pos + ";base64,".len], ";base64,");
    pos += ";base64,".len;
    _ = enc.encode(buf[pos..], raw);
    return buf;
}

/// Encode big-endian ARGB32 pixels (SNI IconPixmap) into a `data:image/png;base64,...` URL
/// using zlib with stored (uncompressed) deflate blocks.
fn encodeArgb32ToPngDataUrl(allocator: Allocator, width: usize, height: usize, argb_be: []const u8) ![]u8 {
    if (width == 0 or height == 0 or width > 512 or height > 512) return error.InvalidDimensions;
    const expected = width * height * 4;
    if (argb_be.len != expected) return error.InvalidDimensions;

    // Raw PNG scanlines: 1 filter byte (0) + RGBA per pixel.
    const row_bytes = 1 + width * 4;
    const raw = try allocator.alloc(u8, row_bytes * height);
    defer allocator.free(raw);

    var y: usize = 0;
    while (y < height) : (y += 1) {
        const dst_row = raw[y * row_bytes .. (y + 1) * row_bytes];
        const src_row = argb_be[y * width * 4 .. (y + 1) * width * 4];
        dst_row[0] = 0; // Filter type: None
        var x: usize = 0;
        while (x < width) : (x += 1) {
            const s = src_row[x * 4 .. x * 4 + 4];
            const d = dst_row[1 + x * 4 .. 1 + x * 4 + 4];
            // ARGB32 big-endian -> RGBA8
            d[0] = s[1]; // R
            d[1] = s[2]; // G
            d[2] = s[3]; // B
            d[3] = s[0]; // A
        }
    }

    // Wrap raw scanlines in zlib stream with stored deflate blocks (max 65535 bytes each).
    var zbuf: std.ArrayList(u8) = .empty;
    defer zbuf.deinit(allocator);
    try zbuf.appendSlice(allocator, &.{ 0x78, 0x01 }); // CMF=8/CINFO=7, FLG=no dict/check

    var off: usize = 0;
    while (true) {
        const remaining = raw.len - off;
        const block_len: usize = @min(remaining, 65535);
        const is_final: u8 = if (off + block_len >= raw.len) 1 else 0;
        const len16: u16 = @intCast(block_len);
        const nlen16: u16 = ~len16;
        try zbuf.appendSlice(allocator, &.{
            is_final,
            @truncate(len16),
            @truncate(len16 >> 8),
            @truncate(nlen16),
            @truncate(nlen16 >> 8),
        });
        try zbuf.appendSlice(allocator, raw[off .. off + block_len]);
        off += block_len;
        if (is_final != 0) break;
    }
    try appendU32Be(allocator, &zbuf, adler32(raw));

    var png: std.ArrayList(u8) = .empty;
    defer png.deinit(allocator);
    try png.appendSlice(allocator, &.{ 0x89, 'P', 'N', 'G', '\r', '\n', 0x1A, '\n' });

    var ihdr: [13]u8 = undefined;
    const w32: u32 = @intCast(width);
    const h32: u32 = @intCast(height);
    ihdr[0] = @truncate(w32 >> 24);
    ihdr[1] = @truncate(w32 >> 16);
    ihdr[2] = @truncate(w32 >> 8);
    ihdr[3] = @truncate(w32);
    ihdr[4] = @truncate(h32 >> 24);
    ihdr[5] = @truncate(h32 >> 16);
    ihdr[6] = @truncate(h32 >> 8);
    ihdr[7] = @truncate(h32);
    ihdr[8] = 8; // bit depth
    ihdr[9] = 6; // color type RGBA
    ihdr[10] = 0; // compression
    ihdr[11] = 0; // filter
    ihdr[12] = 0; // interlace
    try appendPngChunk(allocator, &png, "IHDR", &ihdr);
    try appendPngChunk(allocator, &png, "IDAT", zbuf.items);
    try appendPngChunk(allocator, &png, "IEND", &.{});

    return encodeBase64DataUrl(allocator, "image/png", png.items);
}

// ---------------------------------------------------------------------------
// Icon file lookup
// ---------------------------------------------------------------------------

const max_icon_file_bytes: usize = 512 * 1024;

const icon_sizes = [_][]const u8{
    "scalable", "36x36", "32x32", "48x48", "24x24", "22x22", "16x16", "64x64", "96x96", "128x128", "256x256",
};
const icon_categories = [_][]const u8{
    "status", "apps", "panel", "devices", "actions", "categories", "emblems", "places", "mimetypes",
};
const icon_themes = [_][]const u8{ "hicolor", "Papirus", "Adwaita" };
const icon_exts = [_][]const u8{ ".svg", ".png" };

fn mimeForPath(path: []const u8) ?[]const u8 {
    if (std.ascii.endsWithIgnoreCase(path, ".svg")) return "image/svg+xml";
    if (std.ascii.endsWithIgnoreCase(path, ".png")) return "image/png";
    return null;
}

fn tryReadIconFile(allocator: Allocator, io: std.Io, path: []const u8) !?[]u8 {
    const mime = mimeForPath(path) orelse return null;
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(max_icon_file_bytes)) catch return null;
    defer allocator.free(bytes);
    if (bytes.len == 0) return null;
    return try encodeBase64DataUrl(allocator, mime, bytes);
}

fn tryIconDirect(allocator: Allocator, io: std.Io, dir: []const u8, icon_name: []const u8) !?[]u8 {
    for (icon_exts) |ext| {
        const p = try std.fmt.allocPrint(allocator, "{s}/{s}{s}", .{ dir, icon_name, ext });
        defer allocator.free(p);
        if (try tryReadIconFile(allocator, io, p)) |url| return url;
    }
    return null;
}

fn tryIconInTheme(allocator: Allocator, io: std.Io, theme_dir: []const u8, icon_name: []const u8) !?[]u8 {
    for (icon_sizes) |sz| {
        for (icon_categories) |cat| {
            for (icon_exts) |ext| {
                const p = try std.fmt.allocPrint(allocator, "{s}/{s}/{s}/{s}{s}", .{ theme_dir, sz, cat, icon_name, ext });
                defer allocator.free(p);
                if (try tryReadIconFile(allocator, io, p)) |url| return url;
            }
        }
    }
    return null;
}

fn tryIconInIconsBase(allocator: Allocator, io: std.Io, icons_base: []const u8, icon_name: []const u8) !?[]u8 {
    for (icon_themes) |theme| {
        const td = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ icons_base, theme });
        defer allocator.free(td);
        if (try tryIconInTheme(allocator, io, td, icon_name)) |url| return url;
    }
    if (try tryIconDirect(allocator, io, icons_base, icon_name)) |url| return url;
    return null;
}

fn resolveIconDataUrl(
    allocator: Allocator,
    io: std.Io,
    icon_name: []const u8,
    theme_path: []const u8,
    home: ?[]const u8,
    xdg_data_home: ?[]const u8,
) !?[]u8 {
    if (icon_name.len == 0) return null;
    if (std.mem.indexOf(u8, icon_name, "..") != null) return null;

    if (icon_name[0] == '/') {
        return tryReadIconFile(allocator, io, icon_name);
    }

    if (theme_path.len > 0) {
        if (try tryIconDirect(allocator, io, theme_path, icon_name)) |url| return url;
        if (try tryIconInTheme(allocator, io, theme_path, icon_name)) |url| return url;
        if (try tryIconInIconsBase(allocator, io, theme_path, icon_name)) |url| return url;
    }

    if (xdg_data_home) |xdh| {
        if (xdh.len > 0) {
            const base = try std.fmt.allocPrint(allocator, "{s}/icons", .{xdh});
            defer allocator.free(base);
            if (try tryIconInIconsBase(allocator, io, base, icon_name)) |url| return url;
        }
    }

    if (home) |h| {
        if (h.len > 0) {
            const base = try std.fmt.allocPrint(allocator, "{s}/.local/share/icons", .{h});
            defer allocator.free(base);
            if (try tryIconInIconsBase(allocator, io, base, icon_name)) |url| return url;
        }
    }

    if (try tryIconInIconsBase(allocator, io, "/usr/share/icons", icon_name)) |url| return url;
    if (try tryIconDirect(allocator, io, "/usr/share/pixmaps", icon_name)) |url| return url;

    return null;
}

// ---------------------------------------------------------------------------
// D-Bus thread state
// ---------------------------------------------------------------------------

const TrackedItem = struct {
    id: []u8,
    service: []u8,
    owner: []u8,
    path: []u8,

    title: []u8,
    tooltip: []u8,
    status: Status = .active,
    icon: ?[]u8 = null,
    menu_only: bool = false,
    menu_path: []u8,

    dirty: bool = true,
    loaded: bool = false,

    fn deinit(self: *TrackedItem, allocator: Allocator) void {
        allocator.free(self.id);
        allocator.free(self.service);
        allocator.free(self.owner);
        allocator.free(self.path);
        allocator.free(self.title);
        allocator.free(self.tooltip);
        if (self.icon) |ic| allocator.free(ic);
        allocator.free(self.menu_path);
    }
};

const watcher_name: [*:0]const u8 = "org.kde.StatusNotifierWatcher";
const watcher_path: [*:0]const u8 = "/StatusNotifierWatcher";
const watcher_iface: [*:0]const u8 = "org.kde.StatusNotifierWatcher";
const sni_iface: [*:0]const u8 = "org.kde.StatusNotifierItem";
const menu_iface: [*:0]const u8 = "com.canonical.dbusmenu";
const props_iface: [*:0]const u8 = "org.freedesktop.DBus.Properties";
const introspect_iface: [*:0]const u8 = "org.freedesktop.DBus.Introspectable";
const peer_iface: [*:0]const u8 = "org.freedesktop.DBus.Peer";
const dbus_name: [*:0]const u8 = "org.freedesktop.DBus";
const dbus_path: [*:0]const u8 = "/org/freedesktop/DBus";

const watcher_introspect_xml: [*:0]const u8 =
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

const LoopState = struct {
    tray: *Tray,
    allocator: Allocator,
    d: *const DbusFns,
    conn: *DBusConnection,
    host_name: [:0]u8,
    home: ?[]const u8,
    xdg_data_home: ?[]const u8,

    is_watcher: bool = false,
    watcher_items: std.ArrayList([]u8) = .empty,
    watcher_hosts: std.ArrayList([]u8) = .empty,

    items: std.ArrayList(TrackedItem) = .empty,
    snapshot_dirty: bool = false,

    fn deinit(self: *LoopState) void {
        self.allocator.free(self.host_name);
        for (self.watcher_items.items) |it| self.allocator.free(it);
        self.watcher_items.deinit(self.allocator);
        for (self.watcher_hosts.items) |h| self.allocator.free(h);
        self.watcher_hosts.deinit(self.allocator);
        for (self.items.items) |*it| it.deinit(self.allocator);
        self.items.deinit(self.allocator);
    }

    fn callBlocking(self: *LoopState, msg: *DBusMessage, timeout_ms: c_int) ?*DBusMessage {
        var err = DBusError{};
        self.d.dbus_error_init(&err);
        defer self.d.dbus_error_free(&err);
        return self.d.dbus_connection_send_with_reply_and_block(self.conn, msg, timeout_ms, &err);
    }

    fn getNameOwner(self: *LoopState, name: []const u8) ?[]u8 {
        if (name.len == 0) return null;
        if (name[0] == ':') return self.allocator.dupe(u8, name) catch null;
        const name_z = dupeZ(self.allocator, name) catch return null;
        defer self.allocator.free(name_z);
        const msg = self.d.dbus_message_new_method_call(dbus_name, dbus_path, dbus_name, "GetNameOwner") orelse return null;
        defer self.d.dbus_message_unref(msg);
        var app: DBusMessageIter = .{};
        self.d.dbus_message_iter_init_append(msg, &app);
        if (!iterAppendString(self.d, &app, name_z.ptr)) return null;
        const reply = self.callBlocking(msg, 300) orelse return null;
        defer self.d.dbus_message_unref(reply);
        var iter: DBusMessageIter = .{};
        if (self.d.dbus_message_iter_init(reply, &iter) == 0) return null;
        const owner = iterReadString(self.d, &iter) orelse return null;
        return self.allocator.dupe(u8, owner) catch null;
    }

    fn findItemIndex(self: *LoopState, service: []const u8, path: []const u8) ?usize {
        for (self.items.items, 0..) |it, idx| {
            if (std.mem.eql(u8, it.path, path) and
                (std.mem.eql(u8, it.service, service) or std.mem.eql(u8, it.owner, service)))
            {
                return idx;
            }
        }
        return null;
    }

    fn findItemById(self: *LoopState, id: []const u8) ?usize {
        for (self.items.items, 0..) |it, idx| {
            if (std.mem.eql(u8, it.id, id)) return idx;
        }
        return null;
    }

    fn addOrMarkItem(self: *LoopState, canonical_raw: []const u8, sender: []const u8) void {
        const sp = parseServiceAndPath(canonical_raw, sender) orelse return;
        if (self.findItemIndex(sp.service, sp.path)) |idx| {
            self.items.items[idx].dirty = true;
            return;
        }

        const id = if (std.mem.eql(u8, sp.path, "/StatusNotifierItem") and std.mem.indexOfScalar(u8, canonical_raw, '/') == null)
            self.allocator.dupe(u8, sp.service) catch return
        else
            std.fmt.allocPrint(self.allocator, "{s}{s}", .{ sp.service, sp.path }) catch return;
        errdefer self.allocator.free(id);

        // Avoid duplicate IDs.
        if (self.findItemById(id) != null) {
            self.allocator.free(id);
            return;
        }

        const service = self.allocator.dupe(u8, sp.service) catch {
            self.allocator.free(id);
            return;
        };
        errdefer self.allocator.free(service);

        const path = self.allocator.dupe(u8, sp.path) catch {
            self.allocator.free(id);
            self.allocator.free(service);
            return;
        };
        errdefer self.allocator.free(path);

        const owner = self.getNameOwner(sp.service) orelse self.allocator.dupe(u8, sp.service) catch {
            self.allocator.free(id);
            self.allocator.free(service);
            self.allocator.free(path);
            return;
        };
        errdefer self.allocator.free(owner);

        const empty1 = self.allocator.dupe(u8, "") catch return;
        const empty2 = self.allocator.dupe(u8, "") catch {
            self.allocator.free(empty1);
            return;
        };
        const empty3 = self.allocator.dupe(u8, "") catch {
            self.allocator.free(empty1);
            self.allocator.free(empty2);
            return;
        };

        self.items.append(self.allocator, .{
            .id = id,
            .service = service,
            .owner = owner,
            .path = path,
            .title = empty1,
            .tooltip = empty2,
            .menu_path = empty3,
            .dirty = true,
            .loaded = false,
        }) catch {
            self.allocator.free(id);
            self.allocator.free(service);
            self.allocator.free(owner);
            self.allocator.free(path);
            self.allocator.free(empty1);
            self.allocator.free(empty2);
            self.allocator.free(empty3);
        };
    }

    fn removeItemsForName(self: *LoopState, name: []const u8) void {
        // Tracked items
        var i: usize = 0;
        while (i < self.items.items.len) {
            const it = &self.items.items[i];
            if (std.mem.eql(u8, it.service, name) or std.mem.eql(u8, it.owner, name)) {
                var removed = self.items.orderedRemove(i);
                removed.deinit(self.allocator);
                self.snapshot_dirty = true;
            } else {
                i += 1;
            }
        }

        // Watcher list
        var wi: usize = 0;
        while (wi < self.watcher_items.items.len) {
            const raw = self.watcher_items.items[wi];
            const sp = parseServiceAndPath(raw, "") orelse {
                const rem = self.watcher_items.orderedRemove(wi);
                self.allocator.free(rem);
                continue;
            };
            if (std.mem.eql(u8, sp.service, name)) {
                const rem = self.watcher_items.orderedRemove(wi);
                if (self.is_watcher) self.emitWatcherItemSignal("StatusNotifierItemUnregistered", rem);
                self.allocator.free(rem);
            } else {
                wi += 1;
            }
        }

        // Watcher hosts
        var hi: usize = 0;
        while (hi < self.watcher_hosts.items.len) {
            if (std.mem.eql(u8, self.watcher_hosts.items[hi], name)) {
                const rem = self.watcher_hosts.orderedRemove(hi);
                self.allocator.free(rem);
            } else {
                hi += 1;
            }
        }
    }

    fn addWatcherHost(self: *LoopState, host: []const u8) void {
        if (host.len == 0) return;
        for (self.watcher_hosts.items) |h| {
            if (std.mem.eql(u8, h, host)) return;
        }
        const dup = self.allocator.dupe(u8, host) catch return;
        self.watcher_hosts.append(self.allocator, dup) catch self.allocator.free(dup);
    }

    fn addWatcherItem(self: *LoopState, canonical: []const u8) bool {
        if (canonical.len == 0) return false;
        for (self.watcher_items.items) |it| {
            if (std.mem.eql(u8, it, canonical)) return false;
        }
        const dup = self.allocator.dupe(u8, canonical) catch return false;
        self.watcher_items.append(self.allocator, dup) catch {
            self.allocator.free(dup);
            return false;
        };
        return true;
    }

    fn emitWatcherItemSignal(self: *LoopState, member: [*:0]const u8, item: []const u8) void {
        const sig = self.d.dbus_message_new_signal(watcher_path, watcher_iface, member) orelse return;
        defer self.d.dbus_message_unref(sig);
        const item_z = dupeZ(self.allocator, item) catch return;
        defer self.allocator.free(item_z);
        var app: DBusMessageIter = .{};
        self.d.dbus_message_iter_init_append(sig, &app);
        if (!iterAppendString(self.d, &app, item_z.ptr)) return;
        _ = self.d.dbus_connection_send(self.conn, sig, null);
    }

    fn registerWithExistingWatcher(self: *LoopState) void {
        // Register ourselves as a StatusNotifierHost.
        if (self.d.dbus_message_new_method_call(watcher_name, watcher_path, watcher_iface, "RegisterStatusNotifierHost")) |msg| {
            defer self.d.dbus_message_unref(msg);
            var app: DBusMessageIter = .{};
            self.d.dbus_message_iter_init_append(msg, &app);
            if (iterAppendString(self.d, &app, self.host_name.ptr)) {
                if (self.callBlocking(msg, 500)) |reply| {
                    self.d.dbus_message_unref(reply);
                }
            }
        }

        // Read RegisteredStatusNotifierItems property.
        const msg = self.d.dbus_message_new_method_call(watcher_name, watcher_path, props_iface, "Get") orelse return;
        defer self.d.dbus_message_unref(msg);
        var app: DBusMessageIter = .{};
        self.d.dbus_message_iter_init_append(msg, &app);
        if (!iterAppendString(self.d, &app, watcher_iface)) return;
        if (!iterAppendString(self.d, &app, "RegisteredStatusNotifierItems")) return;

        const reply = self.callBlocking(msg, 500) orelse return;
        defer self.d.dbus_message_unref(reply);

        var iter: DBusMessageIter = .{};
        if (self.d.dbus_message_iter_init(reply, &iter) == 0) return;
        if (self.d.dbus_message_iter_get_arg_type(&iter) != DBUS_TYPE_VARIANT) return;
        var var_iter: DBusMessageIter = .{};
        self.d.dbus_message_iter_recurse(&iter, &var_iter);
        if (self.d.dbus_message_iter_get_arg_type(&var_iter) != DBUS_TYPE_ARRAY) return;
        var arr_iter: DBusMessageIter = .{};
        self.d.dbus_message_iter_recurse(&var_iter, &arr_iter);
        while (self.d.dbus_message_iter_get_arg_type(&arr_iter) != DBUS_TYPE_INVALID) {
            if (iterReadString(self.d, &arr_iter)) |raw| {
                self.addOrMarkItem(raw, "");
            }
            if (self.d.dbus_message_iter_next(&arr_iter) == 0) break;
        }
    }

    fn readPixmaps(self: *LoopState, arr_iter: *DBusMessageIter, out: *std.ArrayList(Pixmap)) void {
        var cur = arr_iter.*;
        while (self.d.dbus_message_iter_get_arg_type(&cur) == DBUS_TYPE_STRUCT) {
            var st: DBusMessageIter = .{};
            self.d.dbus_message_iter_recurse(&cur, &st);
            const w = iterReadI32(self.d, &st) orelse 0;
            if (self.d.dbus_message_iter_next(&st) != 0) {
                const h = iterReadI32(self.d, &st) orelse 0;
                if (self.d.dbus_message_iter_next(&st) != 0 and
                    self.d.dbus_message_iter_get_arg_type(&st) == DBUS_TYPE_ARRAY)
                {
                    var bytes_iter: DBusMessageIter = .{};
                    self.d.dbus_message_iter_recurse(&st, &bytes_iter);
                    if (self.d.dbus_message_iter_get_arg_type(&bytes_iter) == 'y') {
                        var ptr: ?[*]const u8 = null;
                        var n_elem: c_int = 0;
                        self.d.dbus_message_iter_get_fixed_array(&bytes_iter, @ptrCast(&ptr), &n_elem);
                        if (ptr != null and n_elem > 0 and w > 0 and h > 0 and w <= 512 and h <= 512) {
                            const len: usize = @intCast(n_elem);
                            const dup = self.allocator.dupe(u8, ptr.?[0..len]) catch break;
                            out.append(self.allocator, .{ .width = w, .height = h, .data = dup }) catch {
                                self.allocator.free(dup);
                                break;
                            };
                        }
                    }
                }
            }
            if (self.d.dbus_message_iter_next(&cur) == 0) break;
        }
    }

    fn applyItemProperty(
        self: *LoopState,
        key: []const u8,
        val_iter: *DBusMessageIter,
        title: *[]u8,
        tooltip_title: *[]u8,
        tooltip_desc: *[]u8,
        status: *Status,
        icon_name: *[]u8,
        icon_theme_path: *[]u8,
        attention_icon_name: *[]u8,
        menu_only: *bool,
        menu_path: *[]u8,
        icon_pixmaps: *std.ArrayList(Pixmap),
        attention_pixmaps: *std.ArrayList(Pixmap),
    ) void {
        if (std.mem.eql(u8, key, "Title")) {
            if (iterReadString(self.d, val_iter)) |v| {
                self.replaceStr(title, v);
            }
        } else if (std.mem.eql(u8, key, "Status")) {
            if (iterReadString(self.d, val_iter)) |v| {
                status.* = Status.parse(v);
            }
        } else if (std.mem.eql(u8, key, "IconName")) {
            if (iterReadString(self.d, val_iter)) |v| {
                self.replaceStr(icon_name, v);
            }
        } else if (std.mem.eql(u8, key, "IconThemePath")) {
            if (iterReadString(self.d, val_iter)) |v| {
                self.replaceStr(icon_theme_path, v);
            }
        } else if (std.mem.eql(u8, key, "AttentionIconName")) {
            if (iterReadString(self.d, val_iter)) |v| {
                self.replaceStr(attention_icon_name, v);
            }
        } else if (std.mem.eql(u8, key, "ItemIsMenu")) {
            if (iterReadBool(self.d, val_iter)) |v| {
                menu_only.* = v;
            }
        } else if (std.mem.eql(u8, key, "Menu")) {
            if (iterReadString(self.d, val_iter)) |v| {
                self.replaceStr(menu_path, v);
            }
        } else if (std.mem.eql(u8, key, "ToolTip")) {
            if (self.d.dbus_message_iter_get_arg_type(val_iter) == DBUS_TYPE_STRUCT) {
                var st: DBusMessageIter = .{};
                self.d.dbus_message_iter_recurse(val_iter, &st);
                // (sa(iiay)ss): icon_name, icon_pixmap, title, description
                if (self.d.dbus_message_iter_next(&st) != 0 and
                    self.d.dbus_message_iter_next(&st) != 0)
                {
                    if (iterReadString(self.d, &st)) |tt| {
                        self.replaceStr(tooltip_title, tt);
                    }
                    if (self.d.dbus_message_iter_next(&st) != 0) {
                        if (iterReadString(self.d, &st)) |td| {
                            self.replaceStr(tooltip_desc, td);
                        }
                    }
                }
            }
        } else if (std.mem.eql(u8, key, "IconPixmap")) {
            if (self.d.dbus_message_iter_get_arg_type(val_iter) == DBUS_TYPE_ARRAY) {
                var arr: DBusMessageIter = .{};
                self.d.dbus_message_iter_recurse(val_iter, &arr);
                self.readPixmaps(&arr, icon_pixmaps);
            }
        } else if (std.mem.eql(u8, key, "AttentionIconPixmap")) {
            if (self.d.dbus_message_iter_get_arg_type(val_iter) == DBUS_TYPE_ARRAY) {
                var arr: DBusMessageIter = .{};
                self.d.dbus_message_iter_recurse(val_iter, &arr);
                self.readPixmaps(&arr, attention_pixmaps);
            }
        }
    }

    fn replaceStr(self: *LoopState, dst: *[]u8, val: []const u8) void {
        const dup = self.allocator.dupe(u8, val) catch return;
        self.allocator.free(dst.*);
        dst.* = dup;
    }

    fn refreshItem(self: *LoopState, idx: usize) void {
        var it = &self.items.items[idx];
        it.dirty = false;

        const dest_z = dupeZ(self.allocator, it.service) catch return;
        defer self.allocator.free(dest_z);
        const path_z = dupeZ(self.allocator, it.path) catch return;
        defer self.allocator.free(path_z);

        var title = self.allocator.dupe(u8, it.title) catch return;
        errdefer self.allocator.free(title);
        var tooltip_title = self.allocator.dupe(u8, "") catch return;
        defer self.allocator.free(tooltip_title);
        var tooltip_desc = self.allocator.dupe(u8, "") catch return;
        defer self.allocator.free(tooltip_desc);
        var status = it.status;
        var icon_name = self.allocator.dupe(u8, "") catch return;
        defer self.allocator.free(icon_name);
        var icon_theme_path = self.allocator.dupe(u8, "") catch return;
        defer self.allocator.free(icon_theme_path);
        var attention_icon_name = self.allocator.dupe(u8, "") catch return;
        defer self.allocator.free(attention_icon_name);
        var menu_only = it.menu_only;
        var menu_path = self.allocator.dupe(u8, it.menu_path) catch return;
        errdefer self.allocator.free(menu_path);

        var icon_pixmaps: std.ArrayList(Pixmap) = .empty;
        defer {
            for (icon_pixmaps.items) |p| self.allocator.free(p.data);
            icon_pixmaps.deinit(self.allocator);
        }
        var attention_pixmaps: std.ArrayList(Pixmap) = .empty;
        defer {
            for (attention_pixmaps.items) |p| self.allocator.free(p.data);
            attention_pixmaps.deinit(self.allocator);
        }

        var got_any = false;
        if (self.d.dbus_message_new_method_call(dest_z.ptr, path_z.ptr, props_iface, "GetAll")) |msg| {
            defer self.d.dbus_message_unref(msg);
            var app: DBusMessageIter = .{};
            self.d.dbus_message_iter_init_append(msg, &app);
            if (iterAppendString(self.d, &app, sni_iface)) {
                if (self.callBlocking(msg, 500)) |reply| {
                    defer self.d.dbus_message_unref(reply);
                    var iter: DBusMessageIter = .{};
                    if (self.d.dbus_message_iter_init(reply, &iter) != 0 and
                        self.d.dbus_message_iter_get_arg_type(&iter) == DBUS_TYPE_ARRAY)
                    {
                        var dict: DBusMessageIter = .{};
                        self.d.dbus_message_iter_recurse(&iter, &dict);
                        while (self.d.dbus_message_iter_get_arg_type(&dict) == DBUS_TYPE_DICT_ENTRY) {
                            var entry: DBusMessageIter = .{};
                            self.d.dbus_message_iter_recurse(&dict, &entry);
                            if (iterReadString(self.d, &entry)) |key| {
                                if (self.d.dbus_message_iter_next(&entry) != 0 and
                                    self.d.dbus_message_iter_get_arg_type(&entry) == DBUS_TYPE_VARIANT)
                                {
                                    var v: DBusMessageIter = .{};
                                    self.d.dbus_message_iter_recurse(&entry, &v);
                                    self.applyItemProperty(
                                        key,
                                        &v,
                                        &title,
                                        &tooltip_title,
                                        &tooltip_desc,
                                        &status,
                                        &icon_name,
                                        &icon_theme_path,
                                        &attention_icon_name,
                                        &menu_only,
                                        &menu_path,
                                        &icon_pixmaps,
                                        &attention_pixmaps,
                                    );
                                    got_any = true;
                                }
                            }
                            if (self.d.dbus_message_iter_next(&dict) == 0) break;
                        }
                    }
                }
            }
        }

        // Fallback to individual Properties.Get calls if GetAll returned nothing.
        if (!got_any) {
            const prop_names = [_][*:0]const u8{
                "Title", "ToolTip", "Status", "IconName", "IconThemePath", "IconPixmap", "AttentionIconName", "ItemIsMenu", "Menu",
            };
            for (prop_names) |pname| {
                const msg = self.d.dbus_message_new_method_call(dest_z.ptr, path_z.ptr, props_iface, "Get") orelse continue;
                defer self.d.dbus_message_unref(msg);
                var app: DBusMessageIter = .{};
                self.d.dbus_message_iter_init_append(msg, &app);
                if (!iterAppendString(self.d, &app, sni_iface)) continue;
                if (!iterAppendString(self.d, &app, pname)) continue;
                const reply = self.callBlocking(msg, 300) orelse continue;
                defer self.d.dbus_message_unref(reply);
                var iter: DBusMessageIter = .{};
                if (self.d.dbus_message_iter_init(reply, &iter) != 0 and
                    self.d.dbus_message_iter_get_arg_type(&iter) == DBUS_TYPE_VARIANT)
                {
                    var v: DBusMessageIter = .{};
                    self.d.dbus_message_iter_recurse(&iter, &v);
                    self.applyItemProperty(
                        std.mem.span(pname),
                        &v,
                        &title,
                        &tooltip_title,
                        &tooltip_desc,
                        &status,
                        &icon_name,
                        &icon_theme_path,
                        &attention_icon_name,
                        &menu_only,
                        &menu_path,
                        &icon_pixmaps,
                        &attention_pixmaps,
                    );
                }
            }
        }

        const tooltip = formatTooltip(self.allocator, tooltip_title, tooltip_desc) catch (self.allocator.dupe(u8, "") catch return);

        // Resolve icon data URL.
        var icon_url: ?[]u8 = null;
        if (status == .needs_attention and attention_icon_name.len > 0) {
            icon_url = resolveIconDataUrl(self.allocator, self.tray.io, attention_icon_name, icon_theme_path, self.home, self.xdg_data_home) catch null;
        }
        if (icon_url == null and status == .needs_attention) {
            if (pickBestPixmap(attention_pixmaps.items)) |pi| {
                const p = attention_pixmaps.items[pi];
                icon_url = encodeArgb32ToPngDataUrl(self.allocator, @intCast(p.width), @intCast(p.height), p.data) catch null;
            }
        }
        if (icon_url == null and icon_name.len > 0) {
            icon_url = resolveIconDataUrl(self.allocator, self.tray.io, icon_name, icon_theme_path, self.home, self.xdg_data_home) catch null;
        }
        if (icon_url == null) {
            if (pickBestPixmap(icon_pixmaps.items)) |pi| {
                const p = icon_pixmaps.items[pi];
                icon_url = encodeArgb32ToPngDataUrl(self.allocator, @intCast(p.width), @intCast(p.height), p.data) catch null;
            }
        }

        const old_icon_eq = (it.icon == null and icon_url == null) or
            (it.icon != null and icon_url != null and std.mem.eql(u8, it.icon.?, icon_url.?));
        const changed = !it.loaded or
            !std.mem.eql(u8, it.title, title) or
            !std.mem.eql(u8, it.tooltip, tooltip) or
            it.status != status or
            it.menu_only != menu_only or
            !std.mem.eql(u8, it.menu_path, menu_path) or
            !old_icon_eq;

        self.allocator.free(it.title);
        it.title = title;
        self.allocator.free(it.tooltip);
        it.tooltip = tooltip;
        it.status = status;
        it.menu_only = menu_only;
        self.allocator.free(it.menu_path);
        it.menu_path = menu_path;
        if (it.icon) |old| self.allocator.free(old);
        it.icon = icon_url;
        it.loaded = true;

        if (changed) self.snapshot_dirty = true;
    }

    fn publishSnapshot(self: *LoopState) void {
        if (!self.snapshot_dirty) return;
        self.snapshot_dirty = false;

        var new_snap: std.ArrayList(SnapshotItem) = .empty;
        errdefer {
            for (new_snap.items) |*s| s.deinit(self.allocator);
            new_snap.deinit(self.allocator);
        }

        for (self.items.items) |it| {
            if (!it.loaded) continue;
            const id = self.allocator.dupe(u8, it.id) catch continue;
            const title = self.allocator.dupe(u8, it.title) catch {
                self.allocator.free(id);
                continue;
            };
            const tooltip = self.allocator.dupe(u8, it.tooltip) catch {
                self.allocator.free(id);
                self.allocator.free(title);
                continue;
            };
            const icon: ?[]u8 = if (it.icon) |ic| self.allocator.dupe(u8, ic) catch null else null;
            new_snap.append(self.allocator, .{
                .id = id,
                .title = title,
                .tooltip = tooltip,
                .icon = icon,
                .status = it.status,
                .menu_only = it.menu_only,
            }) catch {
                self.allocator.free(id);
                self.allocator.free(title);
                self.allocator.free(tooltip);
                if (icon) |ic| self.allocator.free(ic);
            };
        }

        const owned = new_snap.toOwnedSlice(self.allocator) catch return;

        self.tray.state_mutex.lock(self.tray.io) catch {
            freeSnapshot(self.allocator, owned);
            return;
        };
        const old = self.tray.snapshot;
        self.tray.snapshot = owned;
        self.tray.state_mutex.unlock(self.tray.io);
        freeSnapshot(self.allocator, old);

        self.tray.on_change(self.tray.ctx);
    }

    fn sendWatcherPropertyVariant(self: *LoopState, iter: *DBusMessageIter, prop: []const u8) bool {
        if (std.mem.eql(u8, prop, "RegisteredStatusNotifierItems")) {
            var v: DBusMessageIter = .{};
            if (self.d.dbus_message_iter_open_container(iter, DBUS_TYPE_VARIANT, "as", &v) == 0) return false;
            var arr: DBusMessageIter = .{};
            if (self.d.dbus_message_iter_open_container(&v, DBUS_TYPE_ARRAY, "s", &arr) == 0) return false;
            for (self.watcher_items.items) |it| {
                const it_z = dupeZ(self.allocator, it) catch continue;
                defer self.allocator.free(it_z);
                _ = iterAppendString(self.d, &arr, it_z.ptr);
            }
            _ = self.d.dbus_message_iter_close_container(&v, &arr);
            _ = self.d.dbus_message_iter_close_container(iter, &v);
            return true;
        }
        if (std.mem.eql(u8, prop, "IsStatusNotifierHostRegistered")) {
            var v: DBusMessageIter = .{};
            if (self.d.dbus_message_iter_open_container(iter, DBUS_TYPE_VARIANT, "b", &v) == 0) return false;
            _ = iterAppendBool(self.d, &v, self.watcher_hosts.items.len > 0);
            _ = self.d.dbus_message_iter_close_container(iter, &v);
            return true;
        }
        if (std.mem.eql(u8, prop, "ProtocolVersion")) {
            var v: DBusMessageIter = .{};
            if (self.d.dbus_message_iter_open_container(iter, DBUS_TYPE_VARIANT, "i", &v) == 0) return false;
            _ = iterAppendI32(self.d, &v, 0);
            _ = self.d.dbus_message_iter_close_container(iter, &v);
            return true;
        }
        return false;
    }

    fn sendEmptyReply(self: *LoopState, msg: *DBusMessage) void {
        if (self.d.dbus_message_get_no_reply(msg) != 0) return;
        const reply = self.d.dbus_message_new_method_return(msg) orelse return;
        defer self.d.dbus_message_unref(reply);
        _ = self.d.dbus_connection_send(self.conn, reply, null);
    }

    fn sendErrorReply(self: *LoopState, msg: *DBusMessage, err_name: [*:0]const u8, err_msg: [*:0]const u8) void {
        if (self.d.dbus_message_get_no_reply(msg) != 0) return;
        const reply = self.d.dbus_message_new_error(msg, err_name, err_msg) orelse return;
        defer self.d.dbus_message_unref(reply);
        _ = self.d.dbus_connection_send(self.conn, reply, null);
    }

    fn handleWatcherMethodCall(self: *LoopState, msg: *DBusMessage) void {
        const sender = if (self.d.dbus_message_get_sender(msg)) |s| std.mem.span(s) else "";

        if (self.d.dbus_message_is_method_call(msg, peer_iface, "Ping") != 0) {
            self.sendEmptyReply(msg);
            return;
        }
        if (self.d.dbus_message_is_method_call(msg, introspect_iface, "Introspect") != 0) {
            if (self.d.dbus_message_new_method_return(msg)) |reply| {
                defer self.d.dbus_message_unref(reply);
                var app: DBusMessageIter = .{};
                self.d.dbus_message_iter_init_append(reply, &app);
                _ = iterAppendString(self.d, &app, watcher_introspect_xml);
                _ = self.d.dbus_connection_send(self.conn, reply, null);
            }
            return;
        }
        if (self.d.dbus_message_is_method_call(msg, watcher_iface, "RegisterStatusNotifierItem") != 0) {
            var iter: DBusMessageIter = .{};
            var raw: []const u8 = "";
            if (self.d.dbus_message_iter_init(msg, &iter) != 0) {
                raw = iterReadString(self.d, &iter) orelse "";
            }
            // Reply immediately so the caller never blocks waiting on our GetAll back-call.
            self.sendEmptyReply(msg);
            self.d.dbus_connection_flush(self.conn);

            if (parseServiceAndPath(raw, sender)) |sp| {
                const canonical = if (raw.len > 0 and raw[0] != '/' and std.mem.indexOfScalar(u8, raw, '/') != null)
                    self.allocator.dupe(u8, raw) catch return
                else
                    std.fmt.allocPrint(self.allocator, "{s}{s}", .{ sp.service, sp.path }) catch return;
                defer self.allocator.free(canonical);

                if (self.addWatcherItem(canonical)) {
                    self.emitWatcherItemSignal("StatusNotifierItemRegistered", canonical);
                }
                self.addOrMarkItem(canonical, sender);
            }
            return;
        }
        if (self.d.dbus_message_is_method_call(msg, watcher_iface, "RegisterStatusNotifierHost") != 0) {
            var iter: DBusMessageIter = .{};
            if (self.d.dbus_message_iter_init(msg, &iter) != 0) {
                if (iterReadString(self.d, &iter)) |host| {
                    self.addWatcherHost(host);
                }
            }
            self.sendEmptyReply(msg);
            if (self.d.dbus_message_new_signal(watcher_path, watcher_iface, "StatusNotifierHostRegistered")) |sig| {
                defer self.d.dbus_message_unref(sig);
                _ = self.d.dbus_connection_send(self.conn, sig, null);
            }
            return;
        }
        if (self.d.dbus_message_is_method_call(msg, props_iface, "Get") != 0) {
            var iter: DBusMessageIter = .{};
            if (self.d.dbus_message_iter_init(msg, &iter) != 0) {
                _ = iterReadString(self.d, &iter); // iface
                if (self.d.dbus_message_iter_next(&iter) != 0) {
                    if (iterReadString(self.d, &iter)) |prop| {
                        if (self.d.dbus_message_new_method_return(msg)) |reply| {
                            defer self.d.dbus_message_unref(reply);
                            var app: DBusMessageIter = .{};
                            self.d.dbus_message_iter_init_append(reply, &app);
                            if (self.sendWatcherPropertyVariant(&app, prop)) {
                                _ = self.d.dbus_connection_send(self.conn, reply, null);
                                return;
                            }
                        }
                    }
                }
            }
            self.sendErrorReply(msg, "org.freedesktop.DBus.Error.InvalidArgs", "Unknown property");
            return;
        }
        if (self.d.dbus_message_is_method_call(msg, props_iface, "GetAll") != 0) {
            if (self.d.dbus_message_new_method_return(msg)) |reply| {
                defer self.d.dbus_message_unref(reply);
                var app: DBusMessageIter = .{};
                self.d.dbus_message_iter_init_append(reply, &app);
                var dict: DBusMessageIter = .{};
                if (self.d.dbus_message_iter_open_container(&app, DBUS_TYPE_ARRAY, "{sv}", &dict) != 0) {
                    const props = [_][*:0]const u8{
                        "RegisteredStatusNotifierItems",
                        "IsStatusNotifierHostRegistered",
                        "ProtocolVersion",
                    };
                    for (props) |p| {
                        var entry: DBusMessageIter = .{};
                        if (self.d.dbus_message_iter_open_container(&dict, DBUS_TYPE_DICT_ENTRY, null, &entry) != 0) {
                            _ = iterAppendString(self.d, &entry, p);
                            _ = self.sendWatcherPropertyVariant(&entry, std.mem.span(p));
                            _ = self.d.dbus_message_iter_close_container(&dict, &entry);
                        }
                    }
                    _ = self.d.dbus_message_iter_close_container(&app, &dict);
                    _ = self.d.dbus_connection_send(self.conn, reply, null);
                    return;
                }
            }
        }

        self.sendErrorReply(msg, "org.freedesktop.DBus.Error.UnknownMethod", "Unknown method");
    }

    fn handleSignal(self: *LoopState, msg: *DBusMessage) void {
        const sender = if (self.d.dbus_message_get_sender(msg)) |s| std.mem.span(s) else "";
        const path = if (self.d.dbus_message_get_path(msg)) |p| std.mem.span(p) else "";

        if (self.d.dbus_message_is_signal(msg, dbus_name, "NameOwnerChanged") != 0) {
            var iter: DBusMessageIter = .{};
            if (self.d.dbus_message_iter_init(msg, &iter) == 0) return;
            const name = iterReadString(self.d, &iter) orelse return;
            if (self.d.dbus_message_iter_next(&iter) == 0) return;
            const old_owner = iterReadString(self.d, &iter) orelse return;
            if (self.d.dbus_message_iter_next(&iter) == 0) return;
            const new_owner = iterReadString(self.d, &iter) orelse return;

            if (new_owner.len == 0) {
                self.removeItemsForName(name);
                if (old_owner.len > 0) self.removeItemsForName(old_owner);
            } else if (!self.is_watcher and std.mem.eql(u8, name, "org.kde.StatusNotifierWatcher")) {
                // Another watcher took over; re-register as host and sync items.
                self.registerWithExistingWatcher();
            }
            return;
        }

        if (self.d.dbus_message_is_signal(msg, dbus_name, "NameAcquired") != 0) {
            var iter: DBusMessageIter = .{};
            if (self.d.dbus_message_iter_init(msg, &iter) == 0) return;
            const name = iterReadString(self.d, &iter) orelse return;
            if (std.mem.eql(u8, name, "org.kde.StatusNotifierWatcher")) {
                self.is_watcher = true;
                self.addWatcherHost(self.host_name);
                for (self.items.items) |it| {
                    const canonical = std.fmt.allocPrint(self.allocator, "{s}{s}", .{ it.service, it.path }) catch continue;
                    defer self.allocator.free(canonical);
                    _ = self.addWatcherItem(canonical);
                }
            }
            return;
        }

        if (self.d.dbus_message_is_signal(msg, dbus_name, "NameLost") != 0) {
            var iter: DBusMessageIter = .{};
            if (self.d.dbus_message_iter_init(msg, &iter) == 0) return;
            const name = iterReadString(self.d, &iter) orelse return;
            if (std.mem.eql(u8, name, "org.kde.StatusNotifierWatcher")) {
                self.is_watcher = false;
            }
            return;
        }

        if (self.d.dbus_message_is_signal(msg, watcher_iface, "StatusNotifierItemRegistered") != 0) {
            if (self.is_watcher) return;
            var iter: DBusMessageIter = .{};
            if (self.d.dbus_message_iter_init(msg, &iter) == 0) return;
            const raw = iterReadString(self.d, &iter) orelse return;
            self.addOrMarkItem(raw, "");
            return;
        }

        if (self.d.dbus_message_is_signal(msg, watcher_iface, "StatusNotifierItemUnregistered") != 0) {
            if (self.is_watcher) return;
            var iter: DBusMessageIter = .{};
            if (self.d.dbus_message_iter_init(msg, &iter) == 0) return;
            const raw = iterReadString(self.d, &iter) orelse return;
            if (parseServiceAndPath(raw, "")) |sp| {
                var i: usize = 0;
                while (i < self.items.items.len) {
                    const it = &self.items.items[i];
                    if (std.mem.eql(u8, it.path, sp.path) and
                        (std.mem.eql(u8, it.service, sp.service) or std.mem.eql(u8, it.owner, sp.service)))
                    {
                        var removed = self.items.orderedRemove(i);
                        removed.deinit(self.allocator);
                        self.snapshot_dirty = true;
                    } else {
                        i += 1;
                    }
                }
            }
            return;
        }

        if (self.d.dbus_message_get_interface(msg)) |iface_z| {
            const iface = std.mem.span(iface_z);
            if (std.mem.eql(u8, iface, "org.kde.StatusNotifierItem")) {
                const member = if (self.d.dbus_message_get_member(msg)) |m| std.mem.span(m) else "";
                if (std.mem.eql(u8, member, "NewIcon") or
                    std.mem.eql(u8, member, "NewAttentionIcon") or
                    std.mem.eql(u8, member, "NewStatus") or
                    std.mem.eql(u8, member, "NewTitle") or
                    std.mem.eql(u8, member, "NewToolTip"))
                {
                    if (self.findItemIndex(sender, path)) |idx| {
                        self.items.items[idx].dirty = true;
                    }
                }
            }
        }
    }

    fn handleMessage(self: *LoopState, msg: *DBusMessage) void {
        const mtype = self.d.dbus_message_get_type(msg);
        if (mtype == DBUS_MESSAGE_TYPE_METHOD_CALL) {
            const path = if (self.d.dbus_message_get_path(msg)) |p| std.mem.span(p) else "";
            if (std.mem.eql(u8, path, "/StatusNotifierWatcher")) {
                self.handleWatcherMethodCall(msg);
            }
        } else if (mtype == DBUS_MESSAGE_TYPE_SIGNAL) {
            self.handleSignal(msg);
        }
    }

    fn sendSniSimpleAction(self: *LoopState, service: []const u8, path: []const u8, method: [*:0]const u8, scroll_delta: ?i32) void {
        const dest_z = dupeZ(self.allocator, service) catch return;
        defer self.allocator.free(dest_z);
        const path_z = dupeZ(self.allocator, path) catch return;
        defer self.allocator.free(path_z);

        const msg = self.d.dbus_message_new_method_call(dest_z.ptr, path_z.ptr, sni_iface, method) orelse return;
        defer self.d.dbus_message_unref(msg);
        self.d.dbus_message_set_no_reply(msg, 1);

        var app: DBusMessageIter = .{};
        self.d.dbus_message_iter_init_append(msg, &app);
        if (scroll_delta) |delta| {
            _ = iterAppendI32(self.d, &app, delta);
            _ = iterAppendString(self.d, &app, "vertical");
        } else {
            _ = iterAppendI32(self.d, &app, 0);
            _ = iterAppendI32(self.d, &app, 0);
        }
        _ = self.d.dbus_connection_send(self.conn, msg, null);
    }

    /// Items with no Activate method (nm-applet and other AppIndicators) open their menu
    /// on left click instead.
    fn activate(self: *LoopState, idx: usize) void {
        const it = &self.items.items[idx];
        const dest_z = dupeZ(self.allocator, it.service) catch return;
        defer self.allocator.free(dest_z);
        const path_z = dupeZ(self.allocator, it.path) catch return;
        defer self.allocator.free(path_z);

        const msg = self.d.dbus_message_new_method_call(dest_z.ptr, path_z.ptr, sni_iface, "Activate") orelse return;
        defer self.d.dbus_message_unref(msg);
        var app: DBusMessageIter = .{};
        self.d.dbus_message_iter_init_append(msg, &app);
        _ = iterAppendI32(self.d, &app, 0);
        _ = iterAppendI32(self.d, &app, 0);

        var err = DBusError{};
        self.d.dbus_error_init(&err);
        defer self.d.dbus_error_free(&err);
        if (self.d.dbus_connection_send_with_reply_and_block(self.conn, msg, 500, &err)) |reply| {
            self.d.dbus_message_unref(reply);
        } else if (err.name) |name| {
            if (std.mem.eql(u8, std.mem.span(name), "org.freedesktop.DBus.Error.UnknownMethod")) self.openMenu(idx);
        }
    }

    fn sendMenuClick(
        self: *LoopState,
        service: []const u8,
        menu_path: []const u8,
        chosen_id: i32,
        label_path: []const u8,
    ) void {
        const dest_z = dupeZ(self.allocator, service) catch return;
        defer self.allocator.free(dest_z);
        const path_z = dupeZ(self.allocator, menu_path) catch return;
        defer self.allocator.free(path_z);

        var menu_id = chosen_id;
        var entries: std.ArrayList(MenuEntry) = .empty;
        defer freeEntries(self.allocator, &entries);
        var submenus: std.ArrayList(i32) = .empty;
        defer submenus.deinit(self.allocator);
        self.fetchMenu(dest_z.ptr, path_z.ptr, &entries, &submenus);
        if (entries.items.len > 0) menu_id = resolveMenuId(entries.items, chosen_id, label_path) orelse return;

        const msg = self.d.dbus_message_new_method_call(dest_z.ptr, path_z.ptr, menu_iface, "Event") orelse return;
        defer self.d.dbus_message_unref(msg);
        self.d.dbus_message_set_no_reply(msg, 1);

        var app: DBusMessageIter = .{};
        self.d.dbus_message_iter_init_append(msg, &app);
        if (!iterAppendI32(self.d, &app, menu_id)) return;
        if (!iterAppendString(self.d, &app, "clicked")) return;
        var v: DBusMessageIter = .{};
        if (self.d.dbus_message_iter_open_container(&app, DBUS_TYPE_VARIANT, "i", &v) == 0) return;
        _ = iterAppendI32(self.d, &v, 0);
        _ = self.d.dbus_message_iter_close_container(&app, &v);
        _ = iterAppendU32(self.d, &app, 0);
        _ = self.d.dbus_connection_send(self.conn, msg, null);
    }

    fn parseMenuNode(
        self: *LoopState,
        node_iter: *DBusMessageIter,
        depth: usize,
        parent_path: []const u8,
        entries: *std.ArrayList(MenuEntry),
        submenus: *std.ArrayList(i32),
    ) void {
        if (depth > 16 or entries.items.len >= 512) return;
        if (self.d.dbus_message_iter_get_arg_type(node_iter) != DBUS_TYPE_STRUCT) return;

        var st: DBusMessageIter = .{};
        self.d.dbus_message_iter_recurse(node_iter, &st);
        const menu_id = iterReadI32(self.d, &st) orelse return;
        if (self.d.dbus_message_iter_next(&st) == 0) return;

        var label_raw: []const u8 = "";
        var enabled = true;
        var visible = true;
        var is_separator = false;
        var is_submenu = false;
        var toggle_type: []const u8 = "";
        var toggle_state: i32 = -1;

        if (self.d.dbus_message_iter_get_arg_type(&st) == DBUS_TYPE_ARRAY) {
            var dict: DBusMessageIter = .{};
            self.d.dbus_message_iter_recurse(&st, &dict);
            while (self.d.dbus_message_iter_get_arg_type(&dict) == DBUS_TYPE_DICT_ENTRY) {
                var e: DBusMessageIter = .{};
                self.d.dbus_message_iter_recurse(&dict, &e);
                if (iterReadString(self.d, &e)) |key| {
                    if (self.d.dbus_message_iter_next(&e) != 0 and
                        self.d.dbus_message_iter_get_arg_type(&e) == DBUS_TYPE_VARIANT)
                    {
                        var v: DBusMessageIter = .{};
                        self.d.dbus_message_iter_recurse(&e, &v);
                        if (std.mem.eql(u8, key, "label")) {
                            label_raw = iterReadString(self.d, &v) orelse label_raw;
                        } else if (std.mem.eql(u8, key, "enabled")) {
                            enabled = iterReadBool(self.d, &v) orelse enabled;
                        } else if (std.mem.eql(u8, key, "visible")) {
                            visible = iterReadBool(self.d, &v) orelse visible;
                        } else if (std.mem.eql(u8, key, "type")) {
                            const tp = iterReadString(self.d, &v) orelse "";
                            if (std.mem.eql(u8, tp, "separator")) is_separator = true;
                        } else if (std.mem.eql(u8, key, "icon-name")) {
                            // blueman marks the active audio profile with an icon, not a toggle.
                            if (std.mem.eql(u8, iterReadString(self.d, &v) orelse "", "dialog-ok")) {
                                toggle_type = "radio";
                                toggle_state = 1;
                            }
                        } else if (std.mem.eql(u8, key, "children-display")) {
                            const cd = iterReadString(self.d, &v) orelse "";
                            is_submenu = std.mem.eql(u8, cd, "submenu");
                        } else if (std.mem.eql(u8, key, "toggle-type")) {
                            toggle_type = iterReadString(self.d, &v) orelse toggle_type;
                        } else if (std.mem.eql(u8, key, "toggle-state")) {
                            toggle_state = iterReadI32(self.d, &v) orelse toggle_state;
                        }
                    }
                }
                if (self.d.dbus_message_iter_next(&dict) == 0) break;
            }
        }

        var label_path: []u8 = &.{};
        defer self.allocator.free(label_path);
        if (depth > 0) {
            if (!visible) return;
            if (is_separator) {
                self.appendEntry(entries, menu_id, separator_line, "", true);
                return;
            }
            const cleaned = cleanMenuLabel(self.allocator, label_raw) catch return;
            defer self.allocator.free(cleaned);
            if (cleaned.len == 0) return;
            label_path = std.fmt.allocPrint(self.allocator, "{s}\x1f{s}", .{ parent_path, cleaned }) catch return;
            const line = formatMenuLine(self.allocator, depth - 1, cleaned, toggle_type, toggle_state, enabled, is_submenu) catch return;
            defer self.allocator.free(line);
            const clickable = enabled and !is_submenu;
            self.appendEntry(entries, menu_id, line, if (clickable) label_path else "", false);
            if (!enabled) return;
            if (is_submenu) submenus.append(self.allocator, menu_id) catch {};
        }

        if (self.d.dbus_message_iter_next(&st) == 0) return;
        if (self.d.dbus_message_iter_get_arg_type(&st) != DBUS_TYPE_ARRAY) return;

        var children: DBusMessageIter = .{};
        self.d.dbus_message_iter_recurse(&st, &children);
        while (self.d.dbus_message_iter_get_arg_type(&children) == DBUS_TYPE_VARIANT) {
            var cv: DBusMessageIter = .{};
            self.d.dbus_message_iter_recurse(&children, &cv);
            self.parseMenuNode(&cv, depth + 1, label_path, entries, submenus);
            if (self.d.dbus_message_iter_next(&children) == 0) break;
        }
    }

    fn appendEntry(
        self: *LoopState,
        entries: *std.ArrayList(MenuEntry),
        menu_id: i32,
        line: []const u8,
        label_path: []const u8,
        separator: bool,
    ) void {
        const line_copy = self.allocator.dupe(u8, line) catch return;
        const path_copy = self.allocator.dupe(u8, label_path) catch {
            self.allocator.free(line_copy);
            return;
        };
        var entry = MenuEntry{ .menu_id = menu_id, .line = line_copy, .label_path = path_copy, .separator = separator };
        entries.append(self.allocator, entry) catch entry.deinit(self.allocator);
    }

    /// Tell the application a (sub)menu is about to open; some only fill it in then.
    fn aboutToShow(self: *LoopState, dest: [*:0]const u8, path: [*:0]const u8, menu_id: i32) void {
        const msg = self.d.dbus_message_new_method_call(dest, path, menu_iface, "AboutToShow") orelse return;
        defer self.d.dbus_message_unref(msg);
        var app: DBusMessageIter = .{};
        self.d.dbus_message_iter_init_append(msg, &app);
        _ = iterAppendI32(self.d, &app, menu_id);
        if (self.callBlocking(msg, 300)) |reply| self.d.dbus_message_unref(reply);
    }

    /// Append the whole menu, flattened, and the ids of its submenus.
    fn fetchMenu(
        self: *LoopState,
        dest: [*:0]const u8,
        path: [*:0]const u8,
        entries: *std.ArrayList(MenuEntry),
        submenus: *std.ArrayList(i32),
    ) void {
        const msg = self.d.dbus_message_new_method_call(dest, path, menu_iface, "GetLayout") orelse return;
        defer self.d.dbus_message_unref(msg);
        var app: DBusMessageIter = .{};
        self.d.dbus_message_iter_init_append(msg, &app);
        if (!iterAppendI32(self.d, &app, 0)) return;
        if (!iterAppendI32(self.d, &app, -1)) return;
        var props_arr: DBusMessageIter = .{};
        if (self.d.dbus_message_iter_open_container(&app, DBUS_TYPE_ARRAY, "s", &props_arr) == 0) return;
        _ = self.d.dbus_message_iter_close_container(&app, &props_arr);

        const reply = self.callBlocking(msg, 1000) orelse return;
        defer self.d.dbus_message_unref(reply);

        var iter: DBusMessageIter = .{};
        if (self.d.dbus_message_iter_init(reply, &iter) == 0) return;
        // Skip revision (u).
        if (self.d.dbus_message_iter_next(&iter) == 0) return;
        self.parseMenuNode(&iter, 0, "", entries, submenus);
        tidySeparators(self.allocator, entries);
    }

    fn openMenu(self: *LoopState, item_idx: usize) void {
        const it = &self.items.items[item_idx];
        if (it.menu_path.len == 0) return;

        const dest_z = dupeZ(self.allocator, it.service) catch return;
        defer self.allocator.free(dest_z);
        const path_z = dupeZ(self.allocator, it.menu_path) catch return;
        defer self.allocator.free(path_z);

        self.aboutToShow(dest_z.ptr, path_z.ptr, 0);

        var entries: std.ArrayList(MenuEntry) = .empty;
        defer freeEntries(self.allocator, &entries);
        var submenus: std.ArrayList(i32) = .empty;
        defer submenus.deinit(self.allocator);
        self.fetchMenu(dest_z.ptr, path_z.ptr, &entries, &submenus);
        if (submenus.items.len > 0) {
            for (submenus.items) |id| self.aboutToShow(dest_z.ptr, path_z.ptr, id);
            freeEntries(self.allocator, &entries);
            entries = .empty;
            submenus.clearRetainingCapacity();
            self.fetchMenu(dest_z.ptr, path_z.ptr, &entries, &submenus);
        }
        if (entries.items.len == 0) return;

        const owned_entries = entries.toOwnedSlice(self.allocator) catch return;
        const service_copy = self.allocator.dupe(u8, it.service) catch {
            for (owned_entries) |*e| e.deinit(self.allocator);
            self.allocator.free(owned_entries);
            return;
        };
        const menu_path_copy = self.allocator.dupe(u8, it.menu_path) catch {
            self.allocator.free(service_copy);
            for (owned_entries) |*e| e.deinit(self.allocator);
            self.allocator.free(owned_entries);
            return;
        };
        const prompt_base = if (it.title.len > 0) it.title else "Menu";
        const prompt = std.fmt.allocPrint(self.allocator, "{s}: ", .{prompt_base}) catch {
            self.allocator.free(service_copy);
            self.allocator.free(menu_path_copy);
            for (owned_entries) |*e| e.deinit(self.allocator);
            self.allocator.free(owned_entries);
            return;
        };

        const worker = self.allocator.create(MenuWorker) catch {
            self.allocator.free(service_copy);
            self.allocator.free(menu_path_copy);
            self.allocator.free(prompt);
            for (owned_entries) |*e| e.deinit(self.allocator);
            self.allocator.free(owned_entries);
            return;
        };
        worker.* = .{
            .tray = self.tray,
            .service = service_copy,
            .menu_path = menu_path_copy,
            .prompt = prompt,
            .entries = owned_entries,
        };

        self.tray.menu_mutex.lock(self.tray.io) catch {
            worker.deinit(self.allocator);
            self.allocator.destroy(worker);
            return;
        };
        self.tray.menu_workers.append(self.allocator, worker) catch {
            self.tray.menu_mutex.unlock(self.tray.io);
            worker.deinit(self.allocator);
            self.allocator.destroy(worker);
            return;
        };
        worker.thread = std.Thread.spawn(.{}, menuWorkerMain, .{worker}) catch {
            _ = self.tray.menu_workers.pop();
            self.tray.menu_mutex.unlock(self.tray.io);
            worker.deinit(self.allocator);
            self.allocator.destroy(worker);
            return;
        };
        self.tray.menu_mutex.unlock(self.tray.io);
    }

    fn reapFinishedMenus(self: *LoopState) void {
        self.tray.menu_mutex.lock(self.tray.io) catch return;
        var finished: std.ArrayList(*MenuWorker) = .empty;
        defer finished.deinit(self.allocator);
        var i: usize = 0;
        while (i < self.tray.menu_workers.items.len) {
            if (self.tray.menu_workers.items[i].done.load(.acquire)) {
                finished.append(self.allocator, self.tray.menu_workers.orderedRemove(i)) catch break;
            } else {
                i += 1;
            }
        }
        self.tray.menu_mutex.unlock(self.tray.io);

        for (finished.items) |w| {
            if (w.thread) |t| t.join();
            w.deinit(self.allocator);
            self.allocator.destroy(w);
        }
    }

    fn handleCommand(self: *LoopState, cmd: Command) void {
        switch (cmd) {
            .user => |u| {
                const idx = self.findItemById(u.id) orelse return;
                const it = &self.items.items[idx];
                switch (u.kind) {
                    .activate => {
                        if (it.menu_only) {
                            self.openMenu(idx);
                        } else {
                            self.activate(idx);
                        }
                    },
                    .secondary => self.sendSniSimpleAction(it.service, it.path, "SecondaryActivate", null),
                    .scroll => self.sendSniSimpleAction(it.service, it.path, "Scroll", u.delta),
                    .menu => self.openMenu(idx),
                }
            },
            .menu_click => |m| {
                self.sendMenuClick(m.service, m.menu_path, m.menu_id, m.label_path);
            },
        }
    }
};

fn menuWorkerMain(worker: *MenuWorker) void {
    defer worker.done.store(true, .release);
    const tray = worker.tray;
    const alloc = tray.allocator;

    var in_pipe: [2]std.posix.fd_t = .{ -1, -1 };
    var out_pipe: [2]std.posix.fd_t = .{ -1, -1 };
    if (c_pipe2(&in_pipe, O_CLOEXEC) != 0) return;
    if (c_pipe2(&out_pipe, O_CLOEXEC) != 0) {
        _ = std.c.close(in_pipe[0]);
        _ = std.c.close(in_pipe[1]);
        return;
    }

    const prompt_z = dupeZ(alloc, worker.prompt) catch {
        _ = std.c.close(in_pipe[0]);
        _ = std.c.close(in_pipe[1]);
        _ = std.c.close(out_pipe[0]);
        _ = std.c.close(out_pipe[1]);
        return;
    };
    defer alloc.free(prompt_z);

    const pid = std.c.fork();
    if (pid < 0) {
        _ = std.c.close(in_pipe[0]);
        _ = std.c.close(in_pipe[1]);
        _ = std.c.close(out_pipe[0]);
        _ = std.c.close(out_pipe[1]);
        return;
    }
    if (pid == 0) {
        _ = dup2(in_pipe[0], 0);
        _ = dup2(out_pipe[1], 1);
        _ = std.c.close(in_pipe[0]);
        _ = std.c.close(in_pipe[1]);
        _ = std.c.close(out_pipe[0]);
        _ = std.c.close(out_pipe[1]);
        const argv = [_:null]?[*:0]const u8{
            "fuzzel",
            "--dmenu",
            "--index",
            "--only-match",
            "--no-run-if-empty",
            "--minimal-lines",
            "--lines=30",
            "--prompt",
            prompt_z.ptr,
        };
        _ = execvp("fuzzel", &argv);
        _exit(127);
    }

    worker.child_pid.store(pid, .release);
    _ = std.c.close(in_pipe[0]);
    _ = std.c.close(out_pipe[1]);

    // Write menu lines to fuzzel stdin.
    var input: std.ArrayList(u8) = .empty;
    defer input.deinit(alloc);
    for (worker.entries) |e| {
        input.appendSlice(alloc, e.line) catch break;
        input.append(alloc, '\n') catch break;
    }
    var written: usize = 0;
    while (written < input.items.len) {
        const n = std.c.write(in_pipe[1], input.items.ptr + written, input.items.len - written);
        if (n <= 0) break;
        written += @intCast(n);
    }
    _ = std.c.close(in_pipe[1]);

    // Read selected index from fuzzel stdout.
    var out_buf: [64]u8 = undefined;
    var out_len: usize = 0;
    while (out_len < out_buf.len) {
        const n = std.c.read(out_pipe[0], out_buf[out_len..].ptr, out_buf.len - out_len);
        if (n <= 0) break;
        out_len += @intCast(n);
    }
    _ = std.c.close(out_pipe[0]);

    var status: c_int = 0;
    _ = std.c.waitpid(pid, &status, 0);
    tray.menu_mutex.lock(tray.io) catch {};
    worker.child_pid.store(0, .release);
    tray.menu_mutex.unlock(tray.io);

    const exited_ok = (status & 0x7f) == 0 and ((status >> 8) & 0xff) == 0;
    if (!exited_ok or tray.stop_requested.load(.acquire)) return;

    const trimmed = std.mem.trim(u8, out_buf[0..out_len], " \t\r\n");
    const sel_idx = std.fmt.parseInt(usize, trimmed, 10) catch return;
    if (sel_idx >= worker.entries.len) return;

    const entry = worker.entries[sel_idx];
    if (entry.label_path.len == 0) return;

    const svc_copy = alloc.dupe(u8, worker.service) catch return;
    const mp_copy = alloc.dupe(u8, worker.menu_path) catch {
        alloc.free(svc_copy);
        return;
    };
    var cmd = Command{ .menu_click = .{
        .service = svc_copy,
        .menu_path = mp_copy,
        .menu_id = entry.menu_id,
        .label_path = alloc.dupe(u8, entry.label_path) catch {
            alloc.free(svc_copy);
            alloc.free(mp_copy);
            return;
        },
    } };
    tray.cmd_mutex.lock(tray.io) catch {
        cmd.deinit(alloc);
        return;
    };
    tray.cmds.append(alloc, cmd) catch {
        tray.cmd_mutex.unlock(tray.io);
        cmd.deinit(alloc);
        return;
    };
    tray.cmd_mutex.unlock(tray.io);
    wakeLoop(tray.wake_w);
}

fn dbusThreadMain(tray: *Tray) void {
    var lib = DbusLib.load() orelse return;
    defer lib.close();
    const d = &lib.f;

    _ = d.dbus_threads_init_default();

    var err = DBusError{};
    d.dbus_error_init(&err);
    const conn = d.dbus_bus_get_private(DBUS_BUS_SESSION, &err) orelse {
        d.dbus_error_free(&err);
        return;
    };
    d.dbus_error_free(&err);
    defer {
        d.dbus_connection_close(conn);
        d.dbus_connection_unref(conn);
    }

    d.dbus_connection_set_exit_on_disconnect(conn, 0);

    var dbus_fd: c_int = -1;
    if (d.dbus_connection_get_unix_fd(conn, &dbus_fd) == 0 or dbus_fd < 0) return;

    const host_name = std.fmt.allocPrintSentinel(tray.allocator, "org.kde.StatusNotifierHost-{d}-1", .{getpid()}, 0) catch return;

    const home: ?[]const u8 = if (std.c.getenv("HOME")) |p| std.mem.span(p) else null;
    const xdg_data_home: ?[]const u8 = if (std.c.getenv("XDG_DATA_HOME")) |p| std.mem.span(p) else null;

    var state = LoopState{
        .tray = tray,
        .allocator = tray.allocator,
        .d = d,
        .conn = conn,
        .host_name = host_name,
        .home = home,
        .xdg_data_home = xdg_data_home,
    };
    defer state.deinit();

    // Request host bus name (best effort).
    d.dbus_error_init(&err);
    _ = d.dbus_bus_request_name(conn, host_name.ptr, 0, &err);
    d.dbus_error_free(&err);

    // Subscribe to signals before querying watcher so we don't miss updates.
    const matches = [_][*:0]const u8{
        "type='signal',interface='org.kde.StatusNotifierWatcher'",
        "type='signal',interface='org.kde.StatusNotifierItem'",
        "type='signal',sender='org.freedesktop.DBus',interface='org.freedesktop.DBus',member='NameOwnerChanged'",
        "type='signal',sender='org.freedesktop.DBus',interface='org.freedesktop.DBus',member='NameAcquired'",
        "type='signal',sender='org.freedesktop.DBus',interface='org.freedesktop.DBus',member='NameLost'",
    };
    for (matches) |rule| {
        d.dbus_error_init(&err);
        d.dbus_bus_add_match(conn, rule, &err);
        d.dbus_error_free(&err);
    }

    // Queue for org.kde.StatusNotifierWatcher (never replace an existing watcher like waybar).
    d.dbus_error_init(&err);
    const name_rc = d.dbus_bus_request_name(conn, watcher_name, 0, &err);
    d.dbus_error_free(&err);

    if (name_rc == DBUS_REQUEST_NAME_REPLY_PRIMARY_OWNER or name_rc == DBUS_REQUEST_NAME_REPLY_ALREADY_OWNER) {
        state.is_watcher = true;
        state.addWatcherHost(state.host_name);
    } else {
        state.is_watcher = false;
        state.registerWithExistingWatcher();
    }

    while (!tray.stop_requested.load(.acquire)) {
        // 1. Drain commands from host / menu workers.
        var batch: std.ArrayList(Command) = .empty;
        defer {
            for (batch.items) |*cmd| cmd.deinit(tray.allocator);
            batch.deinit(tray.allocator);
        }
        tray.cmd_mutex.lock(tray.io) catch break;
        if (tray.cmds.items.len > 0) {
            batch = tray.cmds;
            tray.cmds = .empty;
        }
        tray.cmd_mutex.unlock(tray.io);

        for (batch.items) |cmd| {
            state.handleCommand(cmd);
        }

        // 2. Read & process incoming D-Bus messages.
        if (d.dbus_connection_read_write(conn, 0) == 0 and d.dbus_connection_get_is_connected(conn) == 0) {
            break;
        }
        while (d.dbus_connection_pop_message(conn)) |msg| {
            state.handleMessage(msg);
            d.dbus_message_unref(msg);
        }

        // 3. Refresh any dirty items (coalesced per item).
        var ri: usize = 0;
        while (ri < state.items.items.len) : (ri += 1) {
            if (state.items.items[ri].dirty) {
                state.refreshItem(ri);
            }
        }

        // 4. Publish updated snapshot if anything changed.
        state.publishSnapshot();

        // 5. Flush outgoing messages and reap finished menu worker threads.
        d.dbus_connection_flush(conn);
        state.reapFinishedMenus();

        if (tray.stop_requested.load(.acquire)) break;
        if (d.dbus_connection_get_is_connected(conn) == 0) break;

        // 6. Wait for wake pipe or D-Bus socket activity.
        var pollfds = [2]std.posix.pollfd{
            .{ .fd = tray.wake_r, .events = POLLIN, .revents = 0 },
            .{ .fd = dbus_fd, .events = POLLIN, .revents = 0 },
        };
        // Sleep until there is something to do. A blocking call may already have queued signals
        // (dispatch status 0 = data remains), which the socket would not report again.
        const timeout_ms: c_int = if (d.dbus_connection_get_dispatch_status(conn) == 0)
            0
        else if (d.dbus_connection_has_messages_to_send(conn) != 0) 10 else -1;
        const prc = std.c.poll(&pollfds, 2, timeout_ms);
        if (prc > 0) {
            if ((pollfds[0].revents & POLLIN) != 0) {
                drainWake(tray.wake_r);
            }
            if ((pollfds[1].revents & (POLLERR | POLLHUP)) != 0 and d.dbus_connection_get_is_connected(conn) == 0) {
                break;
            }
        }
    }
}

// ---------------------------------------------------------------------------
// Unit tests (pure helpers & JSON schema; never touches the real session bus)
// ---------------------------------------------------------------------------

test "parseServiceAndPath handles bus name, combined path, and object path" {
    const a = parseServiceAndPath(":1.1399/org/blueman/sni", "").?;
    try std.testing.expectEqualStrings(":1.1399", a.service);
    try std.testing.expectEqualStrings("/org/blueman/sni", a.path);

    const b = parseServiceAndPath("/org/custom/Item", ":1.42").?;
    try std.testing.expectEqualStrings(":1.42", b.service);
    try std.testing.expectEqualStrings("/org/custom/Item", b.path);

    const c = parseServiceAndPath("org.kde.StatusNotifierItem-99-1", "").?;
    try std.testing.expectEqualStrings("org.kde.StatusNotifierItem-99-1", c.service);
    try std.testing.expectEqualStrings("/StatusNotifierItem", c.path);

    try std.testing.expect(parseServiceAndPath("", "") == null);
    try std.testing.expect(parseServiceAndPath("/no/sender", "") == null);
}

test "formatTooltip combines title and description" {
    const alloc = std.testing.allocator;
    const both = try formatTooltip(alloc, "Bluetooth Active", "CMF Buds 30%");
    defer alloc.free(both);
    try std.testing.expectEqualStrings("Bluetooth Active — CMF Buds 30%", both);

    const same = try formatTooltip(alloc, "Network", "Network");
    defer alloc.free(same);
    try std.testing.expectEqualStrings("Network", same);

    const only_t = try formatTooltip(alloc, "Network", "   ");
    defer alloc.free(only_t);
    try std.testing.expectEqualStrings("Network", only_t);

    const empty = try formatTooltip(alloc, "", "\n");
    defer alloc.free(empty);
    try std.testing.expectEqualStrings("", empty);
}

test "cleanMenuLabel strips mnemonics and normalizes whitespace" {
    const alloc = std.testing.allocator;
    const s1 = try cleanMenuLabel(alloc, "_Disconnect\tNow");
    defer alloc.free(s1);
    try std.testing.expectEqualStrings("Disconnect Now", s1);

    const s2 = try cleanMenuLabel(alloc, "Save __As...\n");
    defer alloc.free(s2);
    try std.testing.expectEqualStrings("Save _As...", s2);
}

test "formatMenuLine indents submenus and marks toggles" {
    const alloc = std.testing.allocator;
    const plain = try formatMenuLine(alloc, 0, "Quit", "", -1, true, false);
    defer alloc.free(plain);
    try std.testing.expectEqualStrings("Quit", plain);

    const chk_on = try formatMenuLine(alloc, 1, "Enable Wi-Fi", "checkmark", 1, true, false);
    defer alloc.free(chk_on);
    try std.testing.expectEqualStrings("  [x] Enable Wi-Fi", chk_on);

    const chk_off = try formatMenuLine(alloc, 1, "Auto", "checkmark", 0, true, false);
    defer alloc.free(chk_off);
    try std.testing.expectEqualStrings("  [ ] Auto", chk_off);

    const rad_on = try formatMenuLine(alloc, 2, "High", "radio", 1, true, false);
    defer alloc.free(rad_on);
    try std.testing.expectEqualStrings("    (*) High", rad_on);
}

test "formatMenuLine marks disabled entries and submenus" {
    const alloc = std.testing.allocator;
    const header = try formatMenuLine(alloc, 0, "Wi-Fi Network", "", -1, false, false);
    defer alloc.free(header);
    try std.testing.expectEqualStrings("· Wi-Fi Network", header);

    const sub = try formatMenuLine(alloc, 0, "VPN Connections", "", -1, true, true);
    defer alloc.free(sub);
    try std.testing.expectEqualStrings("VPN Connections ▸", sub);
}

fn testEntry(menu_id: i32, label_path: []const u8, separator: bool) !MenuEntry {
    const alloc = std.testing.allocator;
    return .{
        .menu_id = menu_id,
        .line = try alloc.dupe(u8, ""),
        .label_path = try alloc.dupe(u8, label_path),
        .separator = separator,
    };
}

test "tidySeparators drops leading, repeated and trailing separators" {
    const alloc = std.testing.allocator;
    var entries: std.ArrayList(MenuEntry) = .empty;
    defer freeEntries(alloc, &entries);
    for ([_]bool{ true, false, true, true, false, true }, 0..) |separator, i| {
        try entries.append(alloc, try testEntry(@intCast(i), "", separator));
    }
    tidySeparators(alloc, &entries);
    try std.testing.expectEqual(3, entries.items.len);
    try std.testing.expectEqual(1, entries.items[0].menu_id);
    try std.testing.expectEqual(2, entries.items[1].menu_id);
    try std.testing.expectEqual(4, entries.items[2].menu_id);
}

test "resolveMenuId follows an entry to its new id" {
    const alloc = std.testing.allocator;
    var entries: std.ArrayList(MenuEntry) = .empty;
    defer freeEntries(alloc, &entries);
    try entries.append(alloc, try testEntry(7, "\x1fDisconnect", false));
    try entries.append(alloc, try testEntry(8, "\x1fDisconnect", false));
    try std.testing.expectEqual(8, resolveMenuId(entries.items, 8, "\x1fDisconnect"));
    try std.testing.expectEqual(7, resolveMenuId(entries.items, 3, "\x1fDisconnect"));
    try std.testing.expectEqual(null, resolveMenuId(entries.items, 7, "\x1fConnect"));
}

test "pickBestPixmap picks valid size closest to 36px" {
    var d16: [16 * 16 * 4]u8 = undefined;
    var d32: [32 * 32 * 4]u8 = undefined;
    var d48: [48 * 48 * 4]u8 = undefined;
    var bad: [10]u8 = undefined;
    const list = [_]Pixmap{
        .{ .width = 16, .height = 16, .data = &d16 },
        .{ .width = 32, .height = 32, .data = &bad },
        .{ .width = 32, .height = 32, .data = &d32 },
        .{ .width = 48, .height = 48, .data = &d48 },
    };
    try std.testing.expectEqual(@as(?usize, 2), pickBestPixmap(&list));
    try std.testing.expect(pickBestPixmap(&.{}) == null);
}

test "crc32 and adler32 match standard test vectors" {
    try std.testing.expectEqual(@as(u32, 0xCBF43926), crc32("123456789"));
    try std.testing.expectEqual(@as(u32, 0x091E01DE), adler32("123456789"));
}

test "encodeArgb32ToPngDataUrl produces valid PNG data URL" {
    const alloc = std.testing.allocator;
    // 2x1 ARGB32 big-endian: opaque red, half-transparent green
    const argb = [_]u8{
        0xFF, 0xFF, 0x00, 0x00,
        0x80, 0x00, 0xFF, 0x00,
    };
    const url = try encodeArgb32ToPngDataUrl(alloc, 2, 1, &argb);
    defer alloc.free(url);

    const prefix = "data:image/png;base64,";
    try std.testing.expect(std.mem.startsWith(u8, url, prefix));

    const b64 = url[prefix.len..];
    const dec = std.base64.standard.Decoder;
    const out_len = try dec.calcSizeForSlice(b64);
    const png = try alloc.alloc(u8, out_len);
    defer alloc.free(png);
    try dec.decode(png, b64);

    // PNG signature
    try std.testing.expectEqualSlices(u8, &.{ 0x89, 'P', 'N', 'G', '\r', '\n', 0x1A, '\n' }, png[0..8]);
    // IHDR chunk length=13, type="IHDR", width=2, height=1, depth=8, color=6
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 13, 'I', 'H', 'D', 'R' }, png[8..16]);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 2, 0, 0, 0, 1, 8, 6, 0, 0, 0 }, png[16..29]);
    // IEND chunk at tail
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0, 'I', 'E', 'N', 'D', 0xAE, 0x42, 0x60, 0x82 }, png[png.len - 12 ..]);
}

test "resolveIconDataUrl finds SVG and PNG in IconThemePath and rejects traversal" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(io, .{ .sub_path = "custom.svg", .data = "<svg/>" });
    const dir_path = try tmp.dir.realPathFileAlloc(io, ".", alloc);
    defer alloc.free(dir_path);

    const url = (try resolveIconDataUrl(alloc, io, "custom", dir_path, null, null)).?;
    defer alloc.free(url);
    try std.testing.expect(std.mem.startsWith(u8, url, "data:image/svg+xml;base64,"));

    const abs_svg = try std.fmt.allocPrint(alloc, "{s}/custom.svg", .{dir_path});
    defer alloc.free(abs_svg);
    const abs_url = (try resolveIconDataUrl(alloc, io, abs_svg, "", null, null)).?;
    defer alloc.free(abs_url);
    try std.testing.expectEqualStrings(url, abs_url);

    try std.testing.expect((try resolveIconDataUrl(alloc, io, "../etc/passwd", dir_path, null, null)) == null);
}

test "writeJson emits expected state schema" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    const noop = struct {
        fn f(_: ?*anyopaque) void {}
    }.f;

    var snap = try alloc.alloc(SnapshotItem, 1);
    snap[0] = .{
        .id = try alloc.dupe(u8, ":1.42/org/example/sni"),
        .title = try alloc.dupe(u8, "Example"),
        .tooltip = try alloc.dupe(u8, "Example — Ready"),
        .icon = try alloc.dupe(u8, "data:image/svg+xml;base64,PHN2Zy8+"),
        .status = .needs_attention,
        .menu_only = true,
    };
    defer freeSnapshot(alloc, snap);

    var fake_tray = Tray{
        .allocator = alloc,
        .io = io,
        .on_change = noop,
        .ctx = null,
        .wake_r = -1,
        .wake_w = -1,
        .snapshot = snap,
    };

    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    var s: std.json.Stringify = .{ .writer = &out.writer };
    try writeJson(&fake_tray, &s);

    const expected =
        \\[{"id":":1.42/org/example/sni","title":"Example","tooltip":"Example — Ready","icon":"data:image/svg+xml;base64,PHN2Zy8+","status":"NeedsAttention","menuOnly":true}]
    ;
    try std.testing.expectEqualStrings(expected, out.written());
}

test "public API compiles" {
    _ = &create;
    _ = &writeJson;
    _ = &action;
    _ = &destroy;
}
