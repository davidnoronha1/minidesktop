//! What niri has open, kept up to date from the events it sends.

const std = @import("std");
const Allocator = std.mem.Allocator;
const icons_mod = @import("aerogel").utils.icons;

pub const Workspace = struct {
    id: u64,
    idx: u64,
    name: ?[]const u8,
    output: ?[]const u8,
    active: bool,
    focused: bool,

    fn deinit(self: Workspace, allocator: Allocator) void {
        if (self.name) |n| allocator.free(n);
        if (self.output) |o| allocator.free(o);
    }
};

pub const Window = struct {
    id: u64,
    title: []const u8,
    app_id: []const u8,
    /// A `data:` URL, owned by `AppIcons`.
    icon: ?[]const u8,
    focused: bool,
    workspace_id: ?u64,
    /// Column and row; null for a floating window.
    pos: ?[2]u64,
    /// In logical pixels, with its border.
    width: u32,

    fn deinit(self: Window, allocator: Allocator) void {
        allocator.free(self.title);
        allocator.free(self.app_id);
    }
};

/// The events that are of interest, with the fields that are, in niri's own spelling.
const Event = union(enum) {
    WorkspacesChanged: struct { workspaces: []const Event.Workspace },
    WorkspaceActivated: struct { id: u64, focused: bool },
    WindowsChanged: struct { windows: []const Event.Window },
    WindowOpenedOrChanged: struct { window: Event.Window },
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
        pos_in_scrolling_layout: ?[2]u64 = null,
        tile_size: [2]f64 = .{ 0, 0 },

        fn width(self: Layout) u32 {
            return @intFromFloat(@round(self.tile_size[0]));
        }
    };
};

pub const Model = struct {
    allocator: Allocator,
    workspaces: std.ArrayList(Workspace) = .empty,
    windows: std.ArrayList(Window) = .empty,

    pub fn init(allocator: Allocator) Model {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Model) void {
        for (self.workspaces.items) |ws| ws.deinit(self.allocator);
        self.workspaces.deinit(self.allocator);
        for (self.windows.items) |w| w.deinit(self.allocator);
        self.windows.deinit(self.allocator);
    }

    pub const Dirty = struct {
        workspaces: bool = false,
        windows: bool = false,
    };

    /// Apply one JSON line from niri's EventStream.
    pub fn applyEventLine(self: *Model, line: []const u8, app_icons: ?*icons_mod.AppIcons) !Dirty {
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
                for (self.windows.items) |w| w.deinit(self.allocator);
                self.windows.clearRetainingCapacity();
                for (e.windows) |window| try self.upsertWindow(window, app_icons);
            },
            .WindowOpenedOrChanged => |e| try self.upsertWindow(e.window, app_icons),
            .WindowClosed => |e| return .{ .windows = self.removeWindow(e.id) },
            .WindowFocusChanged => |e| for (self.windows.items) |*w| {
                w.focused = w.id == e.id;
            },
            .WindowLayoutsChanged => |e| for (e.changes) |change| {
                const id, const layout = change;
                for (self.windows.items) |*w| if (w.id == id) {
                    w.pos = layout.pos_in_scrolling_layout;
                    w.width = layout.width();
                };
            },
        }
        std.mem.sort(Window, self.windows.items, {}, windowLessThan);
        return .{ .windows = true };
    }

    fn replaceWorkspaces(self: *Model, list: []const Event.Workspace) !void {
        for (self.workspaces.items) |ws| ws.deinit(self.allocator);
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
        std.mem.sort(Workspace, self.workspaces.items, {}, workspaceLessThan);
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

    fn upsertWindow(self: *Model, window: Event.Window, app_icons: ?*icons_mod.AppIcons) !void {
        const title = try self.allocator.dupe(u8, window.title orelse "");
        errdefer self.allocator.free(title);
        const app_id = try self.allocator.dupe(u8, window.app_id orelse "");
        errdefer self.allocator.free(app_id);

        const at = for (self.windows.items) |*w| {
            if (w.id == window.id) break w;
        } else null;

        const new: Window = .{
            .id = window.id,
            .title = title,
            .app_id = app_id,
            .icon = if (app_icons) |icons| icons.get(app_id) else null,
            .focused = window.is_focused,
            .workspace_id = window.workspace_id,
            .pos = window.layout.pos_in_scrolling_layout,
            .width = window.layout.width(),
        };
        if (at) |w| {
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
};

fn workspaceLessThan(_: void, a: Workspace, b: Workspace) bool {
    const ao = a.output orelse "";
    const bo = b.output orelse "";
    const cmp = std.mem.order(u8, ao, bo);
    if (cmp != .eq) return cmp == .lt;
    if (a.idx != b.idx) return a.idx < b.idx;
    return a.id < b.id;
}

fn windowLessThan(_: void, a: Window, b: Window) bool {
    const aw = a.workspace_id orelse std.math.maxInt(u64);
    const bw = b.workspace_id orelse std.math.maxInt(u64);
    if (aw != bw) return aw < bw;
    // By column, then row. Floating windows come last.
    const floating: [2]u64 = @splat(std.math.maxInt(u64));
    const ap = a.pos orelse floating;
    const bp = b.pos orelse floating;
    if (ap[0] != bp[0]) return ap[0] < bp[0];
    if (ap[1] != bp[1]) return ap[1] < bp[1];
    return a.id < b.id;
}
