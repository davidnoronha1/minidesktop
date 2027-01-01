//! The windows open now, asked of niri (`$NIRI_SOCKET`) each time. For a view that stays open and
//! follows them, use `niri.Niri` instead.

const std = @import("std");
const Allocator = std.mem.Allocator;
const aerogel = @import("aerogel");
const icons_mod = aerogel.utils.icons;
const ipc = @import("niri").ipc;
const Apps = @import("apps.zig").Apps;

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

/// Whether a window with this app ID belongs to the Aerogel app `own`, if there is one.
pub fn isOwnWindow(app_id: []const u8, own: []const u8) bool {
    if (own.len == 0) return false;
    if (std.mem.eql(u8, app_id, own)) return true;
    const rest = std.mem.cutPrefix(u8, app_id, "chrome-localhost__") orelse return false;
    return std.mem.startsWith(u8, rest, own) and std.mem.startsWith(u8, rest[own.len..], "-");
}

pub fn buildWindowList(arena: Allocator, windows_json: []const u8, workspaces_json: []const u8, own: []const u8) ![]WindowInfo {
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
        if (isOwnWindow(app_id, own)) continue;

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

/// The open windows except those of the app `own`, the most recently focused first.
pub fn list(arena: Allocator, io: std.Io, socket_path: []const u8, own: []const u8) ![]WindowInfo {
    const windows = try ipc.sendRequest(arena, io, socket_path, "\"Windows\"", MAX_REPLY_BYTES);
    const workspaces = ipc.sendRequest(arena, io, socket_path, "\"Workspaces\"", MAX_REPLY_BYTES) catch "";
    return buildWindowList(arena, windows, workspaces, own);
}

pub fn focus(io: std.Io, socket_path: []const u8, id: u64) !void {
    try ipc.sendAction(io, socket_path, .{ .FocusWindow = .{ .id = id } });
}

pub const WindowsCap = struct {
    /// For their icons.
    apps: *Apps,
    /// The app this runs in, whose own windows are left out.
    own: []const u8 = "",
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
                const windows = list(arena, self.io, socket_path, self.own) catch {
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

const testing = std.testing;

test "windows: recognizes the app's own" {
    try testing.expect(isOwnWindow("md-launch", "md-launch"));
    try testing.expect(isOwnWindow("chrome-localhost__md-launch-Default", "md-launch"));
    try testing.expect(!isOwnWindow("chromium", "md-launch"));
    try testing.expect(!isOwnWindow("foot", "md-launch"));
    try testing.expect(!isOwnWindow("chrome-localhost__md-launch-Default", "md-lau"));
    try testing.expect(!isOwnWindow("", ""));
}

test "parses, enriches, filters and sorts niri windows" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();

    const workspaces_json =
        \\{"Ok":{"Workspaces":[
        \\  {"id":10,"idx":1,"name":"code","output":"eDP-1"},
        \\  {"id":20,"idx":2,"name":null,"output":"eDP-1"}
        \\]}}
    ;
    const windows_json =
        \\{"Ok":{"Windows":[
        \\  {"id":1,"title":"Older","app_id":"foot","workspace_id":20,"is_focused":false,"layout":{"pos_in_scrolling_layout":[1,1]},"focus_timestamp":{"secs":100,"nanos":0}},
        \\  {"id":2,"title":"Launcher","app_id":"md-launch","workspace_id":10,"is_focused":false,"layout":{"pos_in_scrolling_layout":[1,1]},"focus_timestamp":{"secs":999,"nanos":0}},
        \\  {"id":3,"title":"Web","app_id":"chromium","workspace_id":10,"is_focused":false,"layout":{"pos_in_scrolling_layout":[2,1]},"focus_timestamp":{"secs":200,"nanos":5}},
        \\  {"id":4,"title":"Editor","app_id":"foot","workspace_id":10,"is_focused":true,"layout":{"pos_in_scrolling_layout":[1,1]},"focus_timestamp":{"secs":150,"nanos":0}},
        \\  {"id":5,"title":"NoTs","app_id":"org.gnome.Nautilus","workspace_id":20,"is_focused":false,"layout":{"pos_in_scrolling_layout":[2,1]}}
        \\]}}
    ;

    const found = try buildWindowList(arena.allocator(), windows_json, workspaces_json, "md-launch");
    try testing.expectEqual(@as(usize, 4), found.len);

    // Focused first, then most recent focus_timestamp, then older timestamp, then no timestamp.
    try testing.expectEqual(@as(u64, 4), found[0].id);
    try testing.expectEqualStrings("code", found[0].workspace);
    try testing.expect(found[0].focused);

    try testing.expectEqual(@as(u64, 3), found[1].id);
    try testing.expectEqualStrings("chromium", found[1].appId);
    try testing.expectEqualStrings("code", found[1].workspace);

    try testing.expectEqual(@as(u64, 1), found[2].id);
    try testing.expectEqualStrings("2", found[2].workspace);
    try testing.expectEqual(@as(?u64, 2), found[2].workspaceIdx);

    try testing.expectEqual(@as(u64, 5), found[3].id);

    // A search goes to the browser, not to the focused window.
    const browserWindow = @import("open.zig").browserWindow;
    try testing.expectEqual(@as(?u64, 3), browserWindow(found, "chromium.desktop", ""));
    try testing.expectEqual(@as(?u64, 3), browserWindow(found, "org.chromium.Chromium.desktop", "Chromium"));
    try testing.expectEqual(@as(?u64, null), browserWindow(found, "firefox.desktop", ""));
    try testing.expectEqual(@as(?u64, null), browserWindow(found, "", ""));
}

test "missing NIRI_SOCKET reports unavailable cleanly" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();

    var apps = try Apps.init(arena.allocator(), testing.io, &std.process.Environ.Map.init(arena.allocator()), null);
    var cap: WindowsCap = .{ .apps = &apps };
    const raw = try cap.run(arena.allocator(), .{ .list = .{} });
    try testing.expectEqualStrings("{\"available\":false,\"windows\":[]}", raw.text);
    try testing.expectError(error.NoNiri, cap.run(arena.allocator(), .{ .focus = .{ .id = 1 } }));
    try testing.expectError(error.NoNiri, cap.run(arena.allocator(), .{ .close = .{ .id = 1 } }));
}
