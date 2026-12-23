const std = @import("std");
const Allocator = std.mem.Allocator;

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

/// The page's state, one JSON value each. The names are the ones the page sees; those from
/// `audio` on are sysinfo's topics.
pub const Key = enum { workspaces, windows, tray, audio, backlight, bluetooth, keyboard, power, usage, activity };
const keys = std.meta.fieldNames(Key);

fn emptyValue(key: Key) []const u8 {
    return switch (key) {
        .workspaces, .windows, .tray => "[]",
        else => "null",
    };
}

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
        for (std.enums.values(Key), 0..) |key, i| {
            const empty = emptyValue(key);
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

    pub fn set(self: *Store, key: Key, value: anytype) !void {
        self.replace(key, try std.json.Stringify.valueAlloc(self.allocator, value, .{}));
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
    try store.set(.audio, .{ .outputs = [0]bool{}, .inputs = [0]bool{} });
    const p1 = (try store.takePatchJson(alloc)).?;
    defer alloc.free(p1);
    try std.testing.expectEqualStrings(
        "{\"audio\":{\"outputs\":[],\"inputs\":[]}}",
        p1,
    );

    // Setting identical audio produces no patch.
    try store.set(.audio, .{ .outputs = [0]bool{}, .inputs = [0]bool{} });
    try std.testing.expect((try store.takePatchJson(alloc)) == null);

    // Setting audio to null produces {"audio":null}.
    try store.set(.audio, null);
    const p2 = (try store.takePatchJson(alloc)).?;
    defer alloc.free(p2);
    try std.testing.expectEqualStrings("{\"audio\":null}", p2);

    // Full state always has every key.
    const full = try store.fullStateJson(alloc);
    defer alloc.free(full);
    try std.testing.expectEqualStrings(
        "{\"workspaces\":[],\"windows\":[],\"tray\":[],\"audio\":null,\"backlight\":null,\"bluetooth\":null,\"keyboard\":null,\"power\":null,\"usage\":null,\"activity\":null}",
        full,
    );
}

test "Store suppresses A->B->A within coalesce window" {
    const alloc = std.testing.allocator;
    var store = try Store.init(alloc, std.testing.io);
    defer store.deinit();

    try store.set(.backlight, .{ .percent = 50 });
    try store.set(.backlight, null);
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
