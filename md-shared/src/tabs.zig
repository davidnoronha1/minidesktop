//! Browser tabs, from the extension in launch/chromium-tabs through the aerogel daemon's hub. The
//! daemon needs `--hub`: set `.hub = true` in the window options.

const std = @import("std");
const Allocator = std.mem.Allocator;
const aerogel = @import("aerogel");
const windows = @import("windows.zig");

pub const TabInfo = struct {
    id: i64,
    windowId: i64 = 0,
    title: []const u8 = "",
    url: []const u8 = "",
    favIconUrl: []const u8 = "",
    active: bool = false,
    pinned: bool = false,
    lastAccessed: f64 = 0,
};

const HubTabsPayload = struct {
    tabs: []const TabInfo = &.{},
};

const unavailable: aerogel.JsonRaw = .{ .text = "{\"available\":false,\"connected\":false,\"tabs\":[],\"favicons\":{}}" };

pub const TabsCap = struct {
    io: std.Io = undefined,
    environ_map: *const std.process.Environ.Map = undefined,
    socket_path: ?[]const u8 = null,

    pub const Command = union(enum) {
        list: struct {},
        focus: struct { id: i64, windowId: i64, windowTitle: ?[]const u8 = null },
        close: struct { id: i64 },
    };

    pub fn start(self: *TabsCap, host: aerogel.CapabilityHost) !void {
        self.io = host.io;
        self.environ_map = host.environ_map;
        self.socket_path = host.environ_map.get("NIRI_SOCKET");
    }

    pub fn stop(_: *TabsCap) void {}

    pub fn run(self: *TabsCap, arena: Allocator, command: Command) !aerogel.JsonRaw {
        switch (command) {
            .list => {
                const resp = aerogel.client.hubGet(arena, self.environ_map, null, "tabs") catch {
                    return unavailable;
                };
                defer resp.deinit();
                if (resp.value.@"error") |_| {
                    return unavailable;
                }
                const res = resp.value.result orelse return unavailable;
                const connected = res.connected orelse false;
                const val = res.value orelse return .{ .text = try std.json.Stringify.valueAlloc(arena, .{
                    .available = true,
                    .connected = connected,
                    .tabs = &[_]TabInfo{},
                }, .{}) };
                const tabs_json: []const u8 = blk: {
                    if (val == .object) {
                        if (val.object.get("tabs")) |t| {
                            if (t == .array) break :blk try std.json.Stringify.valueAlloc(arena, t, .{});
                        }
                    } else if (val == .array) {
                        break :blk try std.json.Stringify.valueAlloc(arena, val, .{});
                    }
                    break :blk "[]";
                };
                const favicons_json: []const u8 = blk: {
                    if (val == .object) {
                        if (val.object.get("favicons")) |f| {
                            if (f == .object) break :blk try std.json.Stringify.valueAlloc(arena, f, .{});
                        }
                    }
                    break :blk "{}";
                };
                return .{ .text = try std.fmt.allocPrint(
                    arena,
                    "{{\"available\":true,\"connected\":{s},\"tabs\":{s},\"favicons\":{s}}}",
                    .{ if (connected) "true" else "false", tabs_json, favicons_json },
                ) };
            },
            .focus => |args| {
                const payload = try std.json.Stringify.valueAlloc(arena, .{
                    .action = "focus",
                    .tabId = args.id,
                    .windowId = args.windowId,
                }, .{});
                const resp = try aerogel.client.hubSend(arena, self.environ_map, null, "tabs", payload);
                defer resp.deinit();
                if (resp.value.@"error") |e| {
                    std.debug.print("tabs.focus: {s}: {s}\n", .{ e.code, e.message });
                    return error.TabsFocusFailed;
                }
                if (self.socket_path) |sock| {
                    focusMatchingChromiumWindow(arena, self.io, sock, args.windowTitle);
                }
                return .{ .text = "null" };
            },
            .close => |args| {
                const payload = try std.json.Stringify.valueAlloc(arena, .{
                    .action = "close",
                    .tabId = args.id,
                }, .{});
                const resp = try aerogel.client.hubSend(arena, self.environ_map, null, "tabs", payload);
                defer resp.deinit();
                if (resp.value.@"error") |e| {
                    std.debug.print("tabs.close: {s}: {s}\n", .{ e.code, e.message });
                    return error.TabsCloseFailed;
                }
                return .{ .text = "null" };
            },
        }
    }
};

fn isChromiumAppId(app_id: []const u8) bool {
    return std.mem.eql(u8, app_id, "chromium") or
        std.mem.eql(u8, app_id, "google-chrome") or
        std.mem.eql(u8, app_id, "brave-browser") or
        std.mem.startsWith(u8, app_id, "chromium-");
}

/// The window with `active_title` in its title, or the only one there is.
fn focusMatchingChromiumWindow(arena: Allocator, io: std.Io, socket_path: []const u8, active_title: ?[]const u8) void {
    const title = active_title orelse "";
    var found: ?u64 = null;
    var count: usize = 0;
    for (windows.list(arena, io, socket_path, "") catch return) |window| {
        if (!isChromiumAppId(window.appId)) continue;
        count += 1;
        found = window.id;
        if (title.len > 0 and std.mem.indexOf(u8, window.title, title) != null) {
            count = 1;
            break;
        }
    }
    if (count == 1) windows.focus(io, socket_path, found.?) catch {};
}
