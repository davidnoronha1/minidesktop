const std = @import("std");
const Allocator = std.mem.Allocator;
const c = std.c;
const state_mod = @import("state.zig");
const icons_mod = @import("icons.zig");

const OwnedWorkspace = struct {
    id: u64,
    idx: u64,
    name: ?[]u8 = null,
    output: ?[]u8 = null,
    active: bool = false,
    focused: bool = false,

    fn deinit(self: *OwnedWorkspace, allocator: Allocator) void {
        if (self.name) |n| allocator.free(n);
        if (self.output) |o| allocator.free(o);
    }
};

const OwnedWindow = struct {
    id: u64,
    title: []u8,
    app_id: []u8,
    icon: ?[]u8 = null,
    focused: bool = false,
    workspace_id: ?u64 = null,
    col: u64 = std.math.maxInt(u64),
    row: u64 = std.math.maxInt(u64),

    fn deinit(self: *OwnedWindow, allocator: Allocator) void {
        allocator.free(self.title);
        allocator.free(self.app_id);
        if (self.icon) |ic| allocator.free(ic);
    }
};

pub const Model = struct {
    allocator: Allocator,
    workspaces: std.ArrayList(OwnedWorkspace) = .empty,
    windows: std.ArrayList(OwnedWindow) = .empty,

    pub fn init(allocator: Allocator) Model {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Model) void {
        for (self.workspaces.items) |*ws| ws.deinit(self.allocator);
        self.workspaces.deinit(self.allocator);
        for (self.windows.items) |*w| w.deinit(self.allocator);
        self.windows.deinit(self.allocator);
    }

    pub const Dirty = struct {
        workspaces: bool = false,
        windows: bool = false,
    };

    /// Apply one JSON line from niri's EventStream.
    pub fn applyEventLine(
        self: *Model,
        line: []const u8,
        icon_cache: ?*icons_mod.IconCache,
    ) !Dirty {
        const trimmed = std.mem.trim(u8, line, " \t\r\n");
        if (trimmed.len == 0 or trimmed[0] != '{') return .{};

        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const a = arena.allocator();

        const parsed = std.json.parseFromSliceLeaky(std.json.Value, a, trimmed, .{}) catch return .{};
        if (parsed != .object) return .{};
        const obj = parsed.object;

        var dirty: Dirty = .{};

        if (obj.get("WorkspacesChanged")) |ev| {
            if (ev == .object) {
                if (ev.object.get("workspaces")) |list| {
                    if (list == .array) {
                        try self.replaceWorkspaces(list.array.items);
                        dirty.workspaces = true;
                    }
                }
            }
        } else if (obj.get("WorkspaceActivated")) |ev| {
            if (ev == .object) {
                const id = getU64(ev.object, "id") orelse return dirty;
                const focused = getBool(ev.object, "focused") orelse false;
                self.activateWorkspace(id, focused);
                dirty.workspaces = true;
            }
        } else if (obj.get("WindowsChanged")) |ev| {
            if (ev == .object) {
                if (ev.object.get("windows")) |list| {
                    if (list == .array) {
                        try self.replaceWindows(list.array.items, icon_cache);
                        dirty.windows = true;
                    }
                }
            }
        } else if (obj.get("WindowOpenedOrChanged")) |ev| {
            if (ev == .object) {
                if (ev.object.get("window")) |wval| {
                    if (wval == .object) {
                        try self.upsertWindow(wval.object, icon_cache);
                        dirty.windows = true;
                    }
                }
            }
        } else if (obj.get("WindowClosed")) |ev| {
            if (ev == .object) {
                if (getU64(ev.object, "id")) |id| {
                    if (self.removeWindow(id)) dirty.windows = true;
                }
            }
        } else if (obj.get("WindowFocusChanged")) |ev| {
            if (ev == .object) {
                const id_opt = getU64(ev.object, "id");
                for (self.windows.items) |*w| {
                    w.focused = (id_opt != null and w.id == id_opt.?);
                }
                dirty.windows = true;
            }
        } else if (obj.get("WindowLayoutsChanged")) |ev| {
            if (ev == .object) {
                if (ev.object.get("changes")) |changes| {
                    if (changes == .array) {
                        var changed = false;
                        for (changes.array.items) |pair| {
                            if (pair != .array or pair.array.items.len < 2) continue;
                            const id = valToU64(pair.array.items[0]) orelse continue;
                            const layout = pair.array.items[1];
                            if (layout != .object) continue;
                            const pos = parseLayoutPos(layout.object);
                            for (self.windows.items) |*w| {
                                if (w.id == id) {
                                    if (w.col != pos.col or w.row != pos.row) {
                                        w.col = pos.col;
                                        w.row = pos.row;
                                        changed = true;
                                    }
                                    break;
                                }
                            }
                        }
                        if (changed) {
                            self.sortWindows();
                            dirty.windows = true;
                        }
                    }
                }
            }
        }

        return dirty;
    }

    fn replaceWorkspaces(self: *Model, items: []const std.json.Value) !void {
        for (self.workspaces.items) |*ws| ws.deinit(self.allocator);
        self.workspaces.clearRetainingCapacity();

        for (items) |item| {
            if (item != .object) continue;
            const o = item.object;
            const id = getU64(o, "id") orelse continue;
            const idx = getU64(o, "idx") orelse id;
            const name_dup = if (getStr(o, "name")) |n| try self.allocator.dupe(u8, n) else null;
            errdefer if (name_dup) |n| self.allocator.free(n);
            const out_dup = if (getStr(o, "output")) |out| try self.allocator.dupe(u8, out) else null;
            errdefer if (out_dup) |out| self.allocator.free(out);
            try self.workspaces.append(self.allocator, .{
                .id = id,
                .idx = idx,
                .name = name_dup,
                .output = out_dup,
                .active = getBool(o, "is_active") orelse false,
                .focused = getBool(o, "is_focused") orelse false,
            });
        }
        std.mem.sort(OwnedWorkspace, self.workspaces.items, {}, workspaceLessThan);
    }

    fn activateWorkspace(self: *Model, id: u64, focused: bool) void {
        var target_output: ?[]const u8 = null;
        for (self.workspaces.items) |ws| {
            if (ws.id == id) {
                target_output = ws.output;
                break;
            }
        }
        for (self.workspaces.items) |*ws| {
            const same_output = if (target_output != null and ws.output != null)
                std.mem.eql(u8, target_output.?, ws.output.?)
            else
                target_output == null and ws.output == null;
            if (same_output) {
                ws.active = (ws.id == id);
            }
            if (focused) {
                ws.focused = (ws.id == id);
            }
        }
    }

    fn replaceWindows(
        self: *Model,
        items: []const std.json.Value,
        icon_cache: ?*icons_mod.IconCache,
    ) !void {
        for (self.windows.items) |*w| w.deinit(self.allocator);
        self.windows.clearRetainingCapacity();

        for (items) |item| {
            if (item != .object) continue;
            try self.upsertWindowNoSort(item.object, icon_cache);
        }
        self.sortWindows();
    }

    fn upsertWindow(
        self: *Model,
        o: std.json.ObjectMap,
        icon_cache: ?*icons_mod.IconCache,
    ) !void {
        try self.upsertWindowNoSort(o, icon_cache);
        self.sortWindows();
    }

    fn upsertWindowNoSort(
        self: *Model,
        o: std.json.ObjectMap,
        icon_cache: ?*icons_mod.IconCache,
    ) !void {
        const id = getU64(o, "id") orelse return;
        const title_str = getStr(o, "title") orelse "";
        const app_id_str = getStr(o, "app_id") orelse "";
        const focused = getBool(o, "is_focused") orelse false;
        const workspace_id = getU64(o, "workspace_id");
        const pos = if (o.get("layout")) |lv|
            (if (lv == .object) parseLayoutPos(lv.object) else LayoutPos{})
        else
            LayoutPos{};

        if (focused) {
            for (self.windows.items) |*w| w.focused = false;
        }

        for (self.windows.items) |*w| {
            if (w.id == id) {
                const new_title = try self.allocator.dupe(u8, title_str);
                const new_app_id = try self.allocator.dupe(u8, app_id_str);
                const app_changed = !std.mem.eql(u8, w.app_id, app_id_str);
                self.allocator.free(w.title);
                self.allocator.free(w.app_id);
                w.title = new_title;
                w.app_id = new_app_id;
                w.focused = focused;
                w.workspace_id = workspace_id;
                w.col = pos.col;
                w.row = pos.row;
                if (app_changed) {
                    if (w.icon) |ic| self.allocator.free(ic);
                    w.icon = if (icon_cache) |cache| cache.resolve(self.allocator, app_id_str) else null;
                }
                return;
            }
        }

        const title_dup = try self.allocator.dupe(u8, title_str);
        errdefer self.allocator.free(title_dup);
        const app_id_dup = try self.allocator.dupe(u8, app_id_str);
        errdefer self.allocator.free(app_id_dup);
        const icon_dup = if (icon_cache) |cache| cache.resolve(self.allocator, app_id_str) else null;
        errdefer if (icon_dup) |ic| self.allocator.free(ic);

        try self.windows.append(self.allocator, .{
            .id = id,
            .title = title_dup,
            .app_id = app_id_dup,
            .icon = icon_dup,
            .focused = focused,
            .workspace_id = workspace_id,
            .col = pos.col,
            .row = pos.row,
        });
    }

    fn removeWindow(self: *Model, id: u64) bool {
        for (self.windows.items, 0..) |*w, i| {
            if (w.id == id) {
                w.deinit(self.allocator);
                _ = self.windows.orderedRemove(i);
                return true;
            }
        }
        return false;
    }

    fn sortWindows(self: *Model) void {
        std.mem.sort(OwnedWindow, self.windows.items, {}, windowLessThan);
    }

    pub fn pushToStore(self: *const Model, store: *state_mod.Store, dirty: Dirty) !void {
        if (dirty.workspaces) {
            var list = try self.allocator.alloc(state_mod.Workspace, self.workspaces.items.len);
            defer self.allocator.free(list);
            for (self.workspaces.items, 0..) |ws, i| {
                list[i] = .{
                    .id = ws.id,
                    .idx = ws.idx,
                    .name = ws.name,
                    .output = ws.output,
                    .active = ws.active,
                    .focused = ws.focused,
                };
            }
            try store.setWorkspaces(list);
        }
        if (dirty.windows) {
            var list = try self.allocator.alloc(state_mod.Window, self.windows.items.len);
            defer self.allocator.free(list);
            for (self.windows.items, 0..) |w, i| {
                list[i] = .{
                    .id = w.id,
                    .title = w.title,
                    .app_id = w.app_id,
                    .icon = w.icon,
                    .focused = w.focused,
                    .workspace_id = w.workspace_id,
                    .col = w.col,
                    .row = w.row,
                };
            }
            try store.setWindows(list);
        }
    }
};

const LayoutPos = struct {
    col: u64 = std.math.maxInt(u64),
    row: u64 = std.math.maxInt(u64),
};

fn parseLayoutPos(layout: std.json.ObjectMap) LayoutPos {
    const pos = layout.get("pos_in_scrolling_layout") orelse return .{};
    if (pos != .array or pos.array.items.len < 2) return .{};
    return .{
        .col = valToU64(pos.array.items[0]) orelse std.math.maxInt(u64),
        .row = valToU64(pos.array.items[1]) orelse std.math.maxInt(u64),
    };
}

fn workspaceLessThan(_: void, a: OwnedWorkspace, b: OwnedWorkspace) bool {
    const ao = a.output orelse "";
    const bo = b.output orelse "";
    const cmp = std.mem.order(u8, ao, bo);
    if (cmp != .eq) return cmp == .lt;
    if (a.idx != b.idx) return a.idx < b.idx;
    return a.id < b.id;
}

fn windowLessThan(_: void, a: OwnedWindow, b: OwnedWindow) bool {
    const aw = a.workspace_id orelse std.math.maxInt(u64);
    const bw = b.workspace_id orelse std.math.maxInt(u64);
    if (aw != bw) return aw < bw;
    if (a.col != b.col) return a.col < b.col;
    if (a.row != b.row) return a.row < b.row;
    return a.id < b.id;
}

fn getStr(o: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = o.get(key) orelse return null;
    return if (v == .string) v.string else null;
}

fn getBool(o: std.json.ObjectMap, key: []const u8) ?bool {
    const v = o.get(key) orelse return null;
    return if (v == .bool) v.bool else null;
}

fn getU64(o: std.json.ObjectMap, key: []const u8) ?u64 {
    const v = o.get(key) orelse return null;
    return valToU64(v);
}

fn valToU64(v: std.json.Value) ?u64 {
    return switch (v) {
        .integer => |n| if (n >= 0) @intCast(n) else null,
        else => null,
    };
}

// --- Unix socket client & event stream watcher ---

const AF_UNIX: c_uint = 1;
const SOCK_STREAM: c_uint = 1;
const SHUT_RDWR: c_int = 2;

const SockaddrUn = extern struct {
    family: u16,
    path: [108]u8,
};

extern "c" fn connect(fd: c_int, addr: *const SockaddrUn, addrlen: c.socklen_t) c_int;
extern "c" fn shutdown(fd: c_int, how: c_int) c_int;

fn connectUnix(path: []const u8) !c_int {
    if (path.len == 0 or path.len >= 108) return error.InvalidSocketPath;
    const fd = c.socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return error.SocketFailed;
    errdefer _ = c.close(fd);

    var addr: SockaddrUn = .{
        .family = AF_UNIX,
        .path = std.mem.zeroes([108]u8),
    };
    @memcpy(addr.path[0..path.len], path);
    if (connect(fd, &addr, @sizeOf(SockaddrUn)) < 0) return error.ConnectFailed;
    return fd;
}

fn writeAllFd(fd: c_int, bytes: []const u8) !void {
    var off: usize = 0;
    while (off < bytes.len) {
        const n = c.write(fd, bytes.ptr + off, bytes.len - off);
        if (n > 0) {
            off += @intCast(n);
        } else if (n < 0 and c.errno(n) == .INTR) {
            continue;
        } else {
            return error.WriteFailed;
        }
    }
}

/// Send one JSON request line to `$NIRI_SOCKET` and read one response line.
pub fn sendRequest(allocator: Allocator, socket_path: []const u8, json_line: []const u8) !void {
    const fd = try connectUnix(socket_path);
    defer _ = c.close(fd);

    const payload = try std.fmt.allocPrint(allocator, "{s}\n", .{json_line});
    defer allocator.free(payload);
    try writeAllFd(fd, payload);

    // Drain single response line so niri doesn't log broken pipe.
    var buf: [512]u8 = undefined;
    while (true) {
        const n = c.read(fd, &buf, buf.len);
        if (n <= 0) break;
        if (std.mem.indexOfScalar(u8, buf[0..@intCast(n)], '\n') != null) break;
    }
}

pub fn toggleOverview(allocator: Allocator, socket_path: []const u8) !void {
    try sendRequest(allocator, socket_path, "{\"Action\":{\"ToggleOverview\":{}}}");
}

pub fn focusWorkspace(allocator: Allocator, socket_path: []const u8, id: u64) !void {
    const msg = try std.fmt.allocPrint(
        allocator,
        "{{\"Action\":{{\"FocusWorkspace\":{{\"reference\":{{\"Id\":{d}}}}}}}}}",
        .{id},
    );
    defer allocator.free(msg);
    try sendRequest(allocator, socket_path, msg);
}

pub fn focusWindow(allocator: Allocator, socket_path: []const u8, id: u64) !void {
    const msg = try std.fmt.allocPrint(
        allocator,
        "{{\"Action\":{{\"FocusWindow\":{{\"id\":{d}}}}}}}",
        .{id},
    );
    defer allocator.free(msg);
    try sendRequest(allocator, socket_path, msg);
}

pub fn closeWindow(allocator: Allocator, socket_path: []const u8, id: u64) !void {
    const msg = try std.fmt.allocPrint(
        allocator,
        "{{\"Action\":{{\"CloseWindow\":{{\"id\":{d}}}}}}}",
        .{id},
    );
    defer allocator.free(msg);
    try sendRequest(allocator, socket_path, msg);
}

pub fn maximizeWindow(allocator: Allocator, socket_path: []const u8, id: u64) !void {
    try focusWindow(allocator, socket_path, id);
    try sendRequest(allocator, socket_path, "{\"Action\":{\"MaximizeColumn\":{}}}");
}

pub const Watcher = struct {
    allocator: Allocator,
    io: std.Io,
    socket_path: []u8,
    store: *state_mod.Store,
    icons: ?*icons_mod.IconCache,
    stopping: std.atomic.Value(bool) = .init(false),
    current_fd: std.atomic.Value(c_int) = .init(-1),
    thread: ?std.Thread = null,

    pub fn start(
        allocator: Allocator,
        io: std.Io,
        socket_path: []const u8,
        store: *state_mod.Store,
        icons: ?*icons_mod.IconCache,
    ) !*Watcher {
        const self = try allocator.create(Watcher);
        errdefer allocator.destroy(self);
        self.* = .{
            .allocator = allocator,
            .io = io,
            .socket_path = try allocator.dupe(u8, socket_path),
            .store = store,
            .icons = icons,
        };
        errdefer allocator.free(self.socket_path);
        self.thread = try std.Thread.spawn(.{}, runLoop, .{self});
        return self;
    }

    pub fn stop(self: *Watcher) void {
        self.stopping.store(true, .release);
        const fd = self.current_fd.load(.acquire);
        if (fd >= 0) _ = shutdown(fd, SHUT_RDWR);
        if (self.thread) |t| {
            t.join();
            self.thread = null;
        }
        self.allocator.free(self.socket_path);
        self.allocator.destroy(self);
    }

    fn runLoop(self: *Watcher) void {
        var model = Model.init(self.allocator);
        defer model.deinit();

        while (!self.stopping.load(.acquire)) {
            const fd = connectUnix(self.socket_path) catch {
                if (self.stopping.load(.acquire)) return;
                std.Io.sleep(self.io, .{ .nanoseconds = 500 * std.time.ns_per_ms }, .awake) catch {};
                continue;
            };
            self.current_fd.store(fd, .release);

            self.streamOnce(fd, &model);

            self.current_fd.store(-1, .release);
            _ = c.close(fd);

            if (self.stopping.load(.acquire)) return;
            std.Io.sleep(self.io, .{ .nanoseconds = 250 * std.time.ns_per_ms }, .awake) catch {};
        }
    }

    fn streamOnce(self: *Watcher, fd: c_int, model: *Model) void {
        writeAllFd(fd, "\"EventStream\"\n") catch return;

        var pending: std.ArrayList(u8) = .empty;
        defer pending.deinit(self.allocator);

        var buf: [8192]u8 = undefined;
        while (!self.stopping.load(.acquire)) {
            const n = c.read(fd, &buf, buf.len);
            if (n < 0) {
                if (c.errno(n) == .INTR) continue;
                return;
            }
            if (n == 0) return;

            pending.appendSlice(self.allocator, buf[0..@intCast(n)]) catch return;

            var offset: usize = 0;
            while (std.mem.indexOfScalarPos(u8, pending.items, offset, '\n')) |nl| {
                const line = pending.items[offset..nl];
                offset = nl + 1;
                const dirty = model.applyEventLine(line, self.icons) catch continue;
                if (dirty.workspaces or dirty.windows) {
                    model.pushToStore(self.store, dirty) catch {};
                }
            }
            if (offset > 0) {
                const rem = pending.items.len - offset;
                std.mem.copyForwards(u8, pending.items[0..rem], pending.items[offset..]);
                pending.shrinkRetainingCapacity(rem);
            }
        }
    }
};

test "niri Model handles workspace and window events" {
    const alloc = std.testing.allocator;
    var model = Model.init(alloc);
    defer model.deinit();

    _ = try model.applyEventLine("{\"Ok\":\"Handled\"}", null);
    try std.testing.expectEqual(@as(usize, 0), model.workspaces.items.len);

    const d1 = try model.applyEventLine(
        "{\"WorkspacesChanged\":{\"workspaces\":[{\"id\":2,\"idx\":2,\"name\":null,\"output\":\"eDP-1\",\"is_active\":false,\"is_focused\":false},{\"id\":1,\"idx\":1,\"name\":null,\"output\":\"eDP-1\",\"is_active\":true,\"is_focused\":true}]}}",
        null,
    );
    try std.testing.expect(d1.workspaces);
    try std.testing.expectEqual(@as(u64, 1), model.workspaces.items[0].id);
    try std.testing.expectEqual(@as(u64, 2), model.workspaces.items[1].id);

    const d2 = try model.applyEventLine(
        "{\"WorkspaceActivated\":{\"id\":2,\"focused\":true}}",
        null,
    );
    try std.testing.expect(d2.workspaces);
    try std.testing.expect(!model.workspaces.items[0].active);
    try std.testing.expect(!model.workspaces.items[0].focused);
    try std.testing.expect(model.workspaces.items[1].active);
    try std.testing.expect(model.workspaces.items[1].focused);

    const d3 = try model.applyEventLine(
        "{\"WindowOpenedOrChanged\":{\"window\":{\"id\":10,\"title\":\"Foot\",\"app_id\":\"foot\",\"workspace_id\":2,\"is_focused\":true,\"layout\":{\"pos_in_scrolling_layout\":[2,1]}}}}",
        null,
    );
    try std.testing.expect(d3.windows);
    try std.testing.expectEqual(@as(usize, 1), model.windows.items.len);
    try std.testing.expectEqualStrings("Foot", model.windows.items[0].title);

    _ = try model.applyEventLine(
        "{\"WindowOpenedOrChanged\":{\"window\":{\"id\":11,\"title\":\"Zed\",\"app_id\":\"dev.zed.Zed\",\"workspace_id\":2,\"is_focused\":false,\"layout\":{\"pos_in_scrolling_layout\":[1,1]}}}}",
        null,
    );
    try std.testing.expectEqual(@as(u64, 11), model.windows.items[0].id);
    try std.testing.expectEqual(@as(u64, 10), model.windows.items[1].id);

    _ = try model.applyEventLine("{\"WindowFocusChanged\":{\"id\":11}}", null);
    try std.testing.expect(model.windows.items[0].focused);
    try std.testing.expect(!model.windows.items[1].focused);

    _ = try model.applyEventLine("{\"WindowClosed\":{\"id\":10}}", null);
    try std.testing.expectEqual(@as(usize, 1), model.windows.items.len);
}
