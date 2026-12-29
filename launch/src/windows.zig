//! Open compositor windows via niri IPC (`$NIRI_SOCKET`), exposed as `windows.*`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const aerogel = @import("aerogel");
const icons_mod = aerogel.utils.icons;
const ipc = @import("niri").ipc;
const Apps = @import("md-shared").apps.Apps;

const MAX_REPLY_BYTES = 4 * 1024 * 1024;

pub const FocusTimestamp = struct {
    secs: u64,
    nanos: u32 = 0,
};

pub const WindowInfo = struct {
    id: u64,
    title: []const u8,
    appId: []const u8,
    workspace: []const u8,
    workspaceIdx: ?u64,
    focused: bool,
};

const NiriWorkspace = struct {
    id: u64,
    idx: u64,
    name: ?[]const u8 = null,
    output: ?[]const u8 = null,
};

const NiriWindow = struct {
    id: u64,
    title: ?[]const u8 = null,
    app_id: ?[]const u8 = null,
    workspace_id: ?u64 = null,
    is_focused: bool = false,
    layout: struct {
        pos_in_scrolling_layout: ?[2]u64 = null,
    } = .{},
    focus_timestamp: ?FocusTimestamp = null,
};

const WorkspacesReply = struct { Ok: struct { Workspaces: []const NiriWorkspace } };
const WindowsReply = struct { Ok: struct { Windows: []const NiriWindow } };

const SortItem = struct {
    info: WindowInfo,
    pos: ?[2]u64,
    focus_ts: ?FocusTimestamp,
};

pub fn isLauncherWindow(app_id: []const u8) bool {
    return std.mem.eql(u8, app_id, "md-launch") or
        std.mem.startsWith(u8, app_id, "chrome-localhost__md-launch-");
}

pub fn buildWindowList(arena: Allocator, windows_json: []const u8, workspaces_json: []const u8) ![]WindowInfo {
    const win_reply = try std.json.parseFromSliceLeaky(WindowsReply, arena, windows_json, .{
        .ignore_unknown_fields = true,
    });
    var ws_map: std.AutoHashMapUnmanaged(u64, NiriWorkspace) = .empty;
    if (std.json.parseFromSliceLeaky(WorkspacesReply, arena, workspaces_json, .{
        .ignore_unknown_fields = true,
    })) |ws_reply| {
        for (ws_reply.Ok.Workspaces) |ws| {
            try ws_map.put(arena, ws.id, ws);
        }
    } else |_| {}

    var items: std.ArrayList(SortItem) = .empty;
    for (win_reply.Ok.Windows) |w| {
        const app_id = w.app_id orelse "";
        if (isLauncherWindow(app_id)) continue;

        var workspace: []const u8 = "";
        var workspace_idx: ?u64 = null;
        if (w.workspace_id) |ws_id| {
            if (ws_map.get(ws_id)) |ws| {
                workspace_idx = ws.idx;
                if (ws.name) |name| {
                    if (name.len > 0) workspace = name;
                }
                if (workspace.len == 0) {
                    workspace = try std.fmt.allocPrint(arena, "{d}", .{ws.idx});
                }
            }
        }

        try items.append(arena, .{
            .info = .{
                .id = w.id,
                .title = w.title orelse "",
                .appId = app_id,
                .workspace = workspace,
                .workspaceIdx = workspace_idx,
                .focused = w.is_focused,
            },
            .pos = w.layout.pos_in_scrolling_layout,
            .focus_ts = w.focus_timestamp,
        });
    }

    std.mem.sort(SortItem, items.items, {}, sortItemLessThan);

    const out = try arena.alloc(WindowInfo, items.items.len);
    for (items.items, 0..) |item, i| out[i] = item.info;
    return out;
}

fn sortItemLessThan(_: void, a: SortItem, b: SortItem) bool {
    // Focused window first, then most recently focused, then workspace/layout order.
    if (a.info.focused != b.info.focused) return a.info.focused;
    if (a.focus_ts != null or b.focus_ts != null) {
        if (a.focus_ts == null) return false;
        if (b.focus_ts == null) return true;
        if (a.focus_ts.?.secs != b.focus_ts.?.secs) return a.focus_ts.?.secs > b.focus_ts.?.secs;
        if (a.focus_ts.?.nanos != b.focus_ts.?.nanos) return a.focus_ts.?.nanos > b.focus_ts.?.nanos;
    }
    const aw = a.info.workspaceIdx orelse std.math.maxInt(u64);
    const bw = b.info.workspaceIdx orelse std.math.maxInt(u64);
    if (aw != bw) return aw < bw;
    const floating: [2]u64 = @splat(std.math.maxInt(u64));
    const ap = a.pos orelse floating;
    const bp = b.pos orelse floating;
    if (ap[0] != bp[0]) return ap[0] < bp[0];
    if (ap[1] != bp[1]) return ap[1] < bp[1];
    return a.info.id < b.info.id;
}

/// The open windows, the most recently focused first.
pub fn list(arena: Allocator, io: std.Io, socket_path: []const u8) ![]WindowInfo {
    const windows = try ipc.sendRequest(arena, io, socket_path, "\"Windows\"", MAX_REPLY_BYTES);
    const workspaces = ipc.sendRequest(arena, io, socket_path, "\"Workspaces\"", MAX_REPLY_BYTES) catch "";
    return buildWindowList(arena, windows, workspaces);
}

pub fn focus(io: std.Io, socket_path: []const u8, id: u64) !void {
    try ipc.sendAction(io, socket_path, .{ .FocusWindow = .{ .id = id } });
}

pub const WindowsCap = struct {
    apps: *Apps,
    io: std.Io = undefined,
    socket_path: ?[]const u8 = null,
    app_icons: ?icons_mod.AppIcons = null,

    pub const Command = union(enum) {
        list: struct {},
        icons: struct { ids: []const []const u8 },
        focus: struct { id: u64 },
        close: struct { id: u64 },
    };

    pub fn start(self: *WindowsCap, host: aerogel.CapabilityHost) !void {
        self.io = host.io;
        self.socket_path = host.environ_map.get("NIRI_SOCKET");
        self.app_icons = .{ .allocator = host.allocator, .icons = &self.apps.icons };
    }

    pub fn stop(self: *WindowsCap) void {
        if (self.app_icons) |*ai| ai.deinit();
        self.app_icons = null;
    }

    pub fn run(self: *WindowsCap, arena: Allocator, command: Command) !aerogel.JsonRaw {
        switch (command) {
            .list => {
                const socket_path = self.socket_path orelse return .{ .text = "{\"available\":false,\"windows\":[]}" };
                const windows = list(arena, self.io, socket_path) catch {
                    return .{ .text = "{\"available\":false,\"windows\":[]}" };
                };
                return .{ .text = try std.json.Stringify.valueAlloc(arena, .{
                    .available = true,
                    .windows = windows,
                }, .{}) };
            },
            .icons => |args| {
                var out: std.json.ArrayHashMap([]const u8) = .{};
                if (self.app_icons) |*ai| {
                    for (args.ids) |app_id| {
                        if (ai.get(app_id)) |url| {
                            try out.map.put(arena, app_id, url);
                        }
                    }
                }
                return .{ .text = try std.json.Stringify.valueAlloc(arena, out, .{}) };
            },
            .focus => |args| {
                const socket_path = self.socket_path orelse return error.NoNiri;
                try focus(self.io, socket_path, args.id);
                return .{ .text = "null" };
            },
            .close => |args| {
                const socket_path = self.socket_path orelse return error.NoNiri;
                try ipc.sendAction(self.io, socket_path, .{ .CloseWindow = .{ .id = args.id } });
                return .{ .text = "null" };
            },
        }
    }
};
