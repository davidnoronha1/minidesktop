const std = @import("std");
const Allocator = std.mem.Allocator;
const c = std.c;
const state_mod = @import("state.zig");
const icons_mod = @import("icons.zig");

/// The events that are of interest, with the fields that are, in niri's own spelling.
const Event = union(enum) {
    WorkspacesChanged: struct { workspaces: []const Workspace },
    WorkspaceActivated: struct { id: u64, focused: bool },
    WindowsChanged: struct { windows: []const Window },
    WindowOpenedOrChanged: struct { window: Window },
    WindowClosed: struct { id: u64 },
    WindowFocusChanged: struct { id: ?u64 },
    WindowLayoutsChanged: struct { changes: []const struct { u64, Layout } },

    const Workspace = struct {
        id: u64,
        idx: u64,
        name: ?[]const u8 = null,
        output: ?[]const u8 = null,
        is_active: bool = false,
        is_focused: bool = false,
    };

    const Window = struct {
        id: u64,
        title: ?[]const u8 = null,
        app_id: ?[]const u8 = null,
        workspace_id: ?u64 = null,
        is_focused: bool = false,
        layout: Layout = .{},
    };

    const Layout = struct {
        /// Column and row; null for a floating window.
        pos_in_scrolling_layout: ?[2]u64 = null,

        /// Floating windows come last.
        fn pos(self: Layout) [2]u64 {
            return self.pos_in_scrolling_layout orelse @splat(std.math.maxInt(u64));
        }
    };
};

fn freeWorkspace(allocator: Allocator, ws: state_mod.Workspace) void {
    if (ws.name) |n| allocator.free(n);
    if (ws.output) |o| allocator.free(o);
}

const OwnedWindow = struct {
    id: u64,
    title: []u8,
    app_id: []u8,
    icon: ?[]u8 = null,
    focused: bool = false,
    workspace_id: ?u64 = null,
    pos: [2]u64,

    fn deinit(self: *OwnedWindow, allocator: Allocator) void {
        allocator.free(self.title);
        allocator.free(self.app_id);
        if (self.icon) |ic| allocator.free(ic);
    }
};

pub const Model = struct {
    allocator: Allocator,
    workspaces: std.ArrayList(state_mod.Workspace) = .empty,
    windows: std.ArrayList(OwnedWindow) = .empty,

    pub fn init(allocator: Allocator) Model {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Model) void {
        for (self.workspaces.items) |ws| freeWorkspace(self.allocator, ws);
        self.workspaces.deinit(self.allocator);
        for (self.windows.items) |*w| w.deinit(self.allocator);
        self.windows.deinit(self.allocator);
    }

    pub const Dirty = struct {
        workspaces: bool = false,
        windows: bool = false,
    };

    /// Apply one JSON line from niri's EventStream.
    pub fn applyEventLine(self: *Model, line: []const u8, icon_cache: ?*icons_mod.IconCache) !Dirty {
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        // The reply to the request, and events that aren't in `Event`, don't parse.
        const event = std.json.parseFromSliceLeaky(Event, arena.allocator(), line, .{
            .ignore_unknown_fields = true,
        }) catch return .{};

        switch (event) {
            .WorkspacesChanged => |e| {
                try self.replaceWorkspaces(e.workspaces);
                return .{ .workspaces = true };
            },
            .WorkspaceActivated => |e| {
                self.activateWorkspace(e.id, e.focused);
                return .{ .workspaces = true };
            },
            .WindowsChanged => |e| {
                for (self.windows.items) |*w| w.deinit(self.allocator);
                self.windows.clearRetainingCapacity();
                for (e.windows) |window| try self.upsertWindow(window, icon_cache);
            },
            .WindowOpenedOrChanged => |e| try self.upsertWindow(e.window, icon_cache),
            .WindowClosed => |e| return .{ .windows = self.removeWindow(e.id) },
            .WindowFocusChanged => |e| for (self.windows.items) |*w| {
                w.focused = w.id == e.id;
            },
            .WindowLayoutsChanged => |e| for (e.changes) |change| {
                const id, const layout = change;
                for (self.windows.items) |*w| if (w.id == id) {
                    w.pos = layout.pos();
                };
            },
        }
        std.mem.sort(OwnedWindow, self.windows.items, {}, windowLessThan);
        return .{ .windows = true };
    }

    fn replaceWorkspaces(self: *Model, list: []const Event.Workspace) !void {
        for (self.workspaces.items) |ws| freeWorkspace(self.allocator, ws);
        self.workspaces.clearRetainingCapacity();

        for (list) |ws| {
            const name = if (ws.name) |n| try self.allocator.dupe(u8, n) else null;
            errdefer if (name) |n| self.allocator.free(n);
            const output = if (ws.output) |o| try self.allocator.dupe(u8, o) else null;
            errdefer if (output) |o| self.allocator.free(o);
            try self.workspaces.append(self.allocator, .{
                .id = ws.id,
                .idx = ws.idx,
                .name = name,
                .output = output,
                .active = ws.is_active,
                .focused = ws.is_focused,
            });
        }
        std.mem.sort(state_mod.Workspace, self.workspaces.items, {}, workspaceLessThan);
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

    fn upsertWindow(self: *Model, window: Event.Window, icon_cache: ?*icons_mod.IconCache) !void {
        const title = try self.allocator.dupe(u8, window.title orelse "");
        errdefer self.allocator.free(title);
        const app_id = try self.allocator.dupe(u8, window.app_id orelse "");
        errdefer self.allocator.free(app_id);

        const at = for (self.windows.items) |*w| {
            if (w.id == window.id) break w;
        } else null;
        // Finding an icon takes a while, and the title changes often.
        const known = if (at) |w| std.mem.eql(u8, w.app_id, app_id) else false;
        const icon = if (known) at.?.icon else if (icon_cache) |cache| cache.resolve(self.allocator, app_id) else null;
        errdefer if (!known) if (icon) |ic| self.allocator.free(ic);

        const new: OwnedWindow = .{
            .id = window.id,
            .title = title,
            .app_id = app_id,
            .icon = icon,
            .focused = window.is_focused,
            .workspace_id = window.workspace_id,
            .pos = window.layout.pos(),
        };
        if (at) |w| {
            if (known) w.icon = null;
            w.deinit(self.allocator);
            w.* = new;
        } else try self.windows.append(self.allocator, new);
        if (new.focused) {
            for (self.windows.items) |*w| w.focused = w.id == new.id;
        }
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

    pub fn pushToStore(self: *const Model, store: *state_mod.Store, dirty: Dirty) !void {
        if (dirty.workspaces) try store.set(.workspaces, self.workspaces.items);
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
                };
            }
            try store.set(.windows, list);
        }
    }
};

fn workspaceLessThan(_: void, a: state_mod.Workspace, b: state_mod.Workspace) bool {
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
    // By column, then row.
    if (a.pos[0] != b.pos[0]) return a.pos[0] < b.pos[0];
    if (a.pos[1] != b.pos[1]) return a.pos[1] < b.pos[1];
    return a.id < b.id;
}

// --- Unix socket client & event stream watcher ---

fn connectUnix(io: std.Io, path: []const u8) !std.Io.net.Stream {
    const address: std.Io.net.UnixAddress = try .init(path);
    return address.connect(io);
}

fn writeLine(io: std.Io, stream: std.Io.net.Stream, line: []const u8) !void {
    var buf: [256]u8 = undefined;
    var writer = stream.writer(io, &buf);
    try writer.interface.writeAll(line);
    try writer.interface.writeByte('\n');
    try writer.interface.flush();
}

/// The value of an action that takes no arguments; `.{}` would be written as an array.
pub const NoArgs = struct {};

/// Ask `$NIRI_SOCKET` to do `action`, such as `.{ .CloseWindow = .{ .id = 1 } }`.
pub fn sendAction(io: std.Io, socket_path: []const u8, action: anytype) !void {
    var buf: [256]u8 = undefined;
    var request: std.Io.Writer = .fixed(&buf);
    try std.json.Stringify.value(.{ .Action = action }, .{}, &request);

    const stream = try connectUnix(io, socket_path);
    defer stream.close(io);
    try writeLine(io, stream, request.buffered());

    // Drain single response line so niri doesn't log broken pipe.
    var reply_buf: [512]u8 = undefined;
    var reader = stream.reader(io, &reply_buf);
    _ = reader.interface.discardDelimiterInclusive('\n') catch {};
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
        if (fd >= 0) _ = c.shutdown(fd, c.SHUT.RDWR);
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
            const stream = connectUnix(self.io, self.socket_path) catch {
                if (self.stopping.load(.acquire)) return;
                std.Io.sleep(self.io, .{ .nanoseconds = 500 * std.time.ns_per_ms }, .awake) catch {};
                continue;
            };
            self.current_fd.store(stream.socket.handle, .release);

            self.streamOnce(stream, &model);

            self.current_fd.store(-1, .release);
            stream.close(self.io);

            if (self.stopping.load(.acquire)) return;
            std.Io.sleep(self.io, .{ .nanoseconds = 250 * std.time.ns_per_ms }, .awake) catch {};
        }
    }

    fn streamOnce(self: *Watcher, stream: std.Io.net.Stream, model: *Model) void {
        writeLine(self.io, stream, "\"EventStream\"") catch return;

        var pending: std.ArrayList(u8) = .empty;
        defer pending.deinit(self.allocator);

        var buf: [8192]u8 = undefined;
        while (!self.stopping.load(.acquire)) {
            const n = c.read(stream.socket.handle, &buf, buf.len);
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
            pending.replaceRangeAssumeCapacity(0, offset, "");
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

test "sendAction's request is what niri expects" {
    var buf: [128]u8 = undefined;
    var out: std.Io.Writer = .fixed(&buf);
    try std.json.Stringify.value(.{ .Action = .{ .ToggleOverview = NoArgs{} } }, .{}, &out);
    try std.testing.expectEqualStrings("{\"Action\":{\"ToggleOverview\":{}}}", out.buffered());
}
