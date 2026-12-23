const std = @import("std");
const Allocator = std.mem.Allocator;
const earbuds = @import("earbuds.zig");
const power = @import("power.zig");

pub const Workspace = struct {
    id: u64,
    idx: u64,
    name: ?[]const u8 = null,
    output: ?[]const u8 = null,
    active: bool = false,
    focused: bool = false,
};

pub const Window = struct {
    id: u64,
    title: []const u8,
    app_id: []const u8,
    icon: ?[]const u8 = null,
    focused: bool = false,
    workspace_id: ?u64 = null,
    col: u64 = std.math.maxInt(u64),
    row: u64 = std.math.maxInt(u64),
};

pub const AudioDevice = struct {
    name: []const u8,
    label: []const u8,
    volume: u32,
    muted: bool,
    default: bool,
    headphone: bool,
};

pub const Audio = struct {
    outputs: []const AudioDevice = &.{},
    inputs: []const AudioDevice = &.{},
};

pub const Backlight = struct {
    percent: u32,
};

pub const BluetoothDevice = struct {
    mac: []const u8,
    name: []const u8,
    icon: []const u8 = "",
    paired: bool = false,
    connected: bool = false,
    battery: ?u8 = null,
    /// Left, right and case, for earbuds that report them.
    parts: ?earbuds.Parts = null,
    /// Speaks the earbud protocol. Not sent to the page.
    has_parts: bool = false,
};

pub const Bluetooth = struct {
    powered: bool,
    discovering: bool,
    devices: []const BluetoothDevice,
    /// Address of the device an action is running for.
    busy: ?[]const u8 = null,
    /// Why the last action failed.
    failure: ?[]const u8 = null,
};

pub const WifiSecurity = enum { open, password, enterprise };

pub const WifiNetwork = struct {
    ssid: []const u8,
    signal: u8,
    security: WifiSecurity,
    active: bool = false,
    /// Of the saved profile, if there is one.
    uuid: ?[]const u8 = null,
};

/// A wired or VPN profile.
pub const Connection = struct {
    uuid: []const u8,
    name: []const u8,
    active: bool,
};

pub const Network = struct {
    /// There is a Wi-Fi adapter.
    wifi: bool = false,
    enabled: bool,
    /// NetworkManager's word: full, limited, portal, none or unknown.
    connectivity: []const u8,
    networks: []const WifiNetwork = &.{},
    wired: []const Connection = &.{},
    vpns: []const Connection = &.{},
    scanning: bool = false,
    /// Network name or profile UUID an action is running for.
    busy: ?[]const u8 = null,
    /// Why the last action failed.
    failure: ?[]const u8 = null,
};

pub const System = struct {
    cpu: u8,
    mem: u8,
    vram: ?u8,
};

pub const Key = enum { workspaces, windows, audio, backlight, bluetooth, network, system, power, tray };
const keys = [_][]const u8{ "workspaces", "windows", "audio", "backlight", "bluetooth", "network", "system", "power", "tray" };
const empty_values = [keys.len][]const u8{ "[]", "[]", "null", "null", "null", "null", "null", "null", "[]" };

pub fn writeWorkspacesJson(s: *std.json.Stringify, workspaces: []const Workspace) !void {
    try s.beginArray();
    for (workspaces) |ws| {
        try s.beginObject();
        try s.objectField("id");
        try s.write(ws.id);
        try s.objectField("idx");
        try s.write(ws.idx);
        try s.objectField("name");
        if (ws.name) |n| try s.write(n) else try s.write(null);
        try s.objectField("output");
        if (ws.output) |o| try s.write(o) else try s.write(null);
        try s.objectField("active");
        try s.write(ws.active);
        try s.objectField("focused");
        try s.write(ws.focused);
        try s.endObject();
    }
    try s.endArray();
}

pub fn writeWindowsJson(s: *std.json.Stringify, windows: []const Window) !void {
    try s.beginArray();
    for (windows) |w| {
        try s.beginObject();
        try s.objectField("id");
        try s.write(w.id);
        try s.objectField("title");
        try s.write(w.title);
        try s.objectField("app_id");
        try s.write(w.app_id);
        try s.objectField("icon");
        if (w.icon) |ic| try s.write(ic) else try s.write(null);
        try s.objectField("focused");
        try s.write(w.focused);
        try s.objectField("workspace_id");
        if (w.workspace_id) |wid| try s.write(wid) else try s.write(null);
        try s.endObject();
    }
    try s.endArray();
}

fn serializeWorkspaces(allocator: Allocator, workspaces: []const Workspace) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    errdefer out.deinit();
    var s: std.json.Stringify = .{ .writer = &out.writer };
    try writeWorkspacesJson(&s, workspaces);
    return out.toOwnedSlice();
}

fn serializeWindows(allocator: Allocator, windows: []const Window) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    errdefer out.deinit();
    var s: std.json.Stringify = .{ .writer = &out.writer };
    try writeWindowsJson(&s, windows);
    return out.toOwnedSlice();
}

fn stringify(allocator: Allocator, value: anytype) ![]u8 {
    return std.json.Stringify.valueAlloc(allocator, value, .{});
}

pub const PushFn = *const fn (ctx: ?*anyopaque, patch_json: []const u8) void;
pub const TrayWriteFn = *const fn (ctx: *anyopaque, s: *std.json.Stringify) anyerror!void;

/// Thread-safe state store that caches per-key JSON, coalesces bursts,
/// and emits minimal patch JSON objects containing only changed keys.
pub const Store = struct {
    allocator: Allocator,
    io: std.Io,
    mutex: std.Io.Mutex = .init,
    cond: std.Io.Condition = .init,

    /// Latest serialized value of each top-level key (served by GET /_md/state).
    current: [keys.len][]u8,
    /// Last value pushed over the bridge (for exact diffing and A->B->A suppression).
    pushed: [keys.len][]u8,

    tray_dirty: bool = false,
    has_changes: bool = false,
    stopping: bool = false,
    push_enabled: bool = false,

    push_fn: ?PushFn = null,
    push_ctx: ?*anyopaque = null,

    tray_write_fn: ?TrayWriteFn = null,
    tray_ctx: ?*anyopaque = null,

    sender_thread: ?std.Thread = null,

    pub fn init(allocator: Allocator, io: std.Io) !*Store {
        const self = try allocator.create(Store);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .io = io, .current = undefined, .pushed = undefined };

        var filled: usize = 0;
        errdefer for (0..filled) |i| {
            allocator.free(self.current[i]);
            allocator.free(self.pushed[i]);
        };
        for (empty_values, 0..) |empty, i| {
            self.current[i] = try allocator.dupe(u8, empty);
            errdefer allocator.free(self.current[i]);
            self.pushed[i] = try allocator.dupe(u8, empty);
            filled += 1;
        }
        return self;
    }

    pub fn deinit(self: *Store) void {
        self.stop();
        for (self.current) |v| self.allocator.free(v);
        for (self.pushed) |v| self.allocator.free(v);
        self.allocator.destroy(self);
    }

    pub fn setTraySource(self: *Store, ctx: *anyopaque, write_fn: TrayWriteFn) void {
        self.mutex.lock(self.io) catch return;
        self.tray_ctx = ctx;
        self.tray_write_fn = write_fn;
        self.tray_dirty = true;
        self.has_changes = true;
        self.cond.signal(self.io);
        self.mutex.unlock(self.io);
    }

    pub fn clearTraySource(self: *Store) void {
        self.mutex.lock(self.io) catch return;
        self.tray_ctx = null;
        self.tray_write_fn = null;
        self.mutex.unlock(self.io);
    }

    pub fn startSender(self: *Store, push_fn: PushFn, push_ctx: ?*anyopaque) !void {
        self.mutex.lock(self.io) catch return error.LockFailed;
        self.push_fn = push_fn;
        self.push_ctx = push_ctx;
        self.push_enabled = true;
        self.stopping = false;
        self.mutex.unlock(self.io);

        self.sender_thread = try std.Thread.spawn(.{}, senderLoop, .{self});
    }

    pub fn stop(self: *Store) void {
        self.mutex.lock(self.io) catch return;
        self.stopping = true;
        self.cond.signal(self.io);
        self.mutex.unlock(self.io);

        if (self.sender_thread) |t| {
            t.join();
            self.sender_thread = null;
        }
    }

    pub fn setWorkspaces(self: *Store, workspaces: []const Workspace) !void {
        self.replace(.workspaces, try serializeWorkspaces(self.allocator, workspaces));
    }

    pub fn setWindows(self: *Store, windows: []const Window) !void {
        self.replace(.windows, try serializeWindows(self.allocator, windows));
    }

    pub fn setAudio(self: *Store, audio: ?Audio) !void {
        self.replace(.audio, try stringify(self.allocator, audio));
    }

    pub fn setBacklight(self: *Store, bl: ?Backlight) !void {
        self.replace(.backlight, try stringify(self.allocator, bl));
    }

    pub fn setBluetooth(self: *Store, bluetooth: ?Bluetooth) !void {
        self.replace(.bluetooth, try stringify(self.allocator, bluetooth));
    }

    pub fn setNetwork(self: *Store, network: ?Network) !void {
        self.replace(.network, try stringify(self.allocator, network));
    }

    pub fn setSystem(self: *Store, system: ?System) !void {
        self.replace(.system, try stringify(self.allocator, system));
    }

    pub fn setPower(self: *Store, batteries: []const power.Info) !void {
        self.replace(.power, try stringify(self.allocator, batteries));
    }

    /// Non-blocking callback safe to invoke from tray.zig's thread.
    pub fn markTrayDirty(self: *Store) void {
        self.mutex.lock(self.io) catch return;
        self.tray_dirty = true;
        self.has_changes = true;
        self.cond.signal(self.io);
        self.mutex.unlock(self.io);
    }

    /// Takes ownership of `new_json`.
    fn replace(self: *Store, key: Key, new_json: []u8) void {
        self.mutex.lock(self.io) catch {
            self.allocator.free(new_json);
            return;
        };
        defer self.mutex.unlock(self.io);
        const slot = &self.current[@backingInt(key)];
        if (std.mem.eql(u8, slot.*, new_json)) {
            self.allocator.free(new_json);
            return;
        }
        self.allocator.free(slot.*);
        slot.* = new_json;
        self.has_changes = true;
        self.cond.signal(self.io);
    }

    /// Refresh tray JSON if tray_dirty is set (called outside Store lock to avoid lock inversion).
    fn refreshTrayIfDirty(self: *Store) void {
        self.mutex.lock(self.io) catch return;
        if (!self.tray_dirty) {
            self.mutex.unlock(self.io);
            return;
        }
        const ctx = self.tray_ctx;
        const wfn = self.tray_write_fn;
        self.tray_dirty = false;
        self.mutex.unlock(self.io);

        if (ctx != null and wfn != null) {
            var out: std.Io.Writer.Allocating = .init(self.allocator);
            defer out.deinit();
            var s: std.json.Stringify = .{ .writer = &out.writer };
            wfn.?(ctx.?, &s) catch return;
            const json = out.toOwnedSlice() catch return;
            self.replace(.tray, json);
        }
    }

    /// Return full state JSON (caller owns returned slice).
    pub fn fullStateJson(self: *Store, allocator: Allocator) ![]u8 {
        self.refreshTrayIfDirty();

        self.mutex.lock(self.io) catch return error.LockFailed;
        defer self.mutex.unlock(self.io);

        var out: std.Io.Writer.Allocating = .init(allocator);
        errdefer out.deinit();
        for (keys, self.current, 0..) |name, value, i| {
            try out.writer.print("{c}\"{s}\":{s}", .{ @as(u8, if (i == 0) '{' else ','), name, value });
        }
        try out.writer.writeByte('}');
        return out.toOwnedSlice();
    }

    /// Build a patch JSON containing ONLY keys that differ from what was pushed,
    /// and remember them as pushed. Returns null if nothing changed.
    pub fn takePatchJson(self: *Store, allocator: Allocator) !?[]u8 {
        self.refreshTrayIfDirty();

        self.mutex.lock(self.io) catch return error.LockFailed;
        defer self.mutex.unlock(self.io);

        self.has_changes = false;

        var out: std.Io.Writer.Allocating = .init(allocator);
        defer out.deinit();
        var changed = false;
        for (keys, self.current, &self.pushed) |name, value, *pushed| {
            if (std.mem.eql(u8, value, pushed.*)) continue;
            const copy = try self.allocator.dupe(u8, value);
            self.allocator.free(pushed.*);
            pushed.* = copy;
            try out.writer.print("{c}\"{s}\":{s}", .{ @as(u8, if (changed) ',' else '{'), name, value });
            changed = true;
        }
        if (!changed) return null;
        try out.writer.writeByte('}');
        return try out.toOwnedSlice();
    }

    fn senderLoop(self: *Store) void {
        while (true) {
            self.mutex.lock(self.io) catch return;
            while (!self.has_changes and !self.tray_dirty and !self.stopping) {
                self.cond.wait(self.io, &self.mutex) catch {
                    self.mutex.unlock(self.io);
                    return;
                };
            }
            if (self.stopping) {
                self.mutex.unlock(self.io);
                return;
            }
            const pfn = self.push_fn;
            const pctx = self.push_ctx;
            const enabled = self.push_enabled;
            self.mutex.unlock(self.io);

            // Coalesce rapid event bursts (one frame ~16ms).
            std.Io.sleep(self.io, .{ .nanoseconds = 16 * std.time.ns_per_ms }, .awake) catch {};

            const patch_opt = self.takePatchJson(self.allocator) catch null;
            if (patch_opt) |patch| {
                defer self.allocator.free(patch);
                if (enabled) {
                    if (pfn) |f| f(pctx, patch);
                }
            }
        }
    }
};

test "Store emits only changed keys and suppresses unchanged" {
    const alloc = std.testing.allocator;
    var store = try Store.init(alloc, std.testing.io);
    defer store.deinit();

    // Initially nothing changed from baseline.
    try std.testing.expect((try store.takePatchJson(alloc)) == null);

    // Update audio -> patch contains only "audio".
    try store.setAudio(.{});
    const p1 = (try store.takePatchJson(alloc)).?;
    defer alloc.free(p1);
    try std.testing.expectEqualStrings(
        "{\"audio\":{\"outputs\":[],\"inputs\":[]}}",
        p1,
    );

    // Setting identical audio produces no patch.
    try store.setAudio(.{});
    try std.testing.expect((try store.takePatchJson(alloc)) == null);

    // Setting audio to null produces {"audio":null}.
    try store.setAudio(null);
    const p2 = (try store.takePatchJson(alloc)).?;
    defer alloc.free(p2);
    try std.testing.expectEqualStrings("{\"audio\":null}", p2);

    // Full state always has every key.
    const full = try store.fullStateJson(alloc);
    defer alloc.free(full);
    try std.testing.expectEqualStrings(
        "{\"workspaces\":[],\"windows\":[],\"audio\":null,\"backlight\":null,\"bluetooth\":null,\"network\":null,\"system\":null,\"power\":null,\"tray\":[]}",
        full,
    );
}

test "Store suppresses A->B->A within coalesce window" {
    const alloc = std.testing.allocator;
    var store = try Store.init(alloc, std.testing.io);
    defer store.deinit();

    try store.setBacklight(.{ .percent = 50 });
    try store.setBacklight(null);
    try std.testing.expect((try store.takePatchJson(alloc)) == null);
}

test "Store coalesces workspaces and windows into one patch" {
    const alloc = std.testing.allocator;
    var store = try Store.init(alloc, std.testing.io);
    defer store.deinit();

    try store.setWorkspaces(&.{
        .{ .id = 1, .idx = 1, .name = null, .output = "eDP-1", .active = true, .focused = true },
    });
    try store.setWindows(&.{
        .{ .id = 7, .title = "Term", .app_id = "foot", .icon = null, .focused = true, .workspace_id = 1 },
    });
    const patch = (try store.takePatchJson(alloc)).?;
    defer alloc.free(patch);
    try std.testing.expectEqualStrings(
        "{\"workspaces\":[{\"id\":1,\"idx\":1,\"name\":null,\"output\":\"eDP-1\",\"active\":true,\"focused\":true}],\"windows\":[{\"id\":7,\"title\":\"Term\",\"app_id\":\"foot\",\"icon\":null,\"focused\":true,\"workspace_id\":1}]}",
        patch,
    );
}
