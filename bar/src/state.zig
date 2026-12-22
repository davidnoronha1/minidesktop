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

pub const Audio = struct {
    volume: u32,
    muted: bool,
    headphone: bool,
};

pub const Backlight = struct {
    percent: u32,
};

pub const KeyBit = struct {
    pub const workspaces: u8 = 1 << 0;
    pub const windows: u8 = 1 << 1;
    pub const audio: u8 = 1 << 2;
    pub const backlight: u8 = 1 << 3;
    pub const tray: u8 = 1 << 4;
};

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

pub fn writeAudioJson(s: *std.json.Stringify, audio: ?Audio) !void {
    if (audio) |a| {
        try s.beginObject();
        try s.objectField("volume");
        try s.write(a.volume);
        try s.objectField("muted");
        try s.write(a.muted);
        try s.objectField("headphone");
        try s.write(a.headphone);
        try s.endObject();
    } else {
        try s.write(null);
    }
}

pub fn writeBacklightJson(s: *std.json.Stringify, bl: ?Backlight) !void {
    if (bl) |b| {
        try s.beginObject();
        try s.objectField("percent");
        try s.write(b.percent);
        try s.endObject();
    } else {
        try s.write(null);
    }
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

fn serializeAudio(allocator: Allocator, audio: ?Audio) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    errdefer out.deinit();
    var s: std.json.Stringify = .{ .writer = &out.writer };
    try writeAudioJson(&s, audio);
    return out.toOwnedSlice();
}

fn serializeBacklight(allocator: Allocator, bl: ?Backlight) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    errdefer out.deinit();
    var s: std.json.Stringify = .{ .writer = &out.writer };
    try writeBacklightJson(&s, bl);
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

    // Latest serialized value for each top-level key (served by GET /_md/state).
    ws_json: []u8,
    win_json: []u8,
    audio_json: []u8,
    bl_json: []u8,
    tray_json: []u8,

    // Last value pushed over the bridge (for exact diffing and A->B->A suppression).
    pushed_ws: []u8,
    pushed_win: []u8,
    pushed_audio: []u8,
    pushed_bl: []u8,
    pushed_tray: []u8,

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

        const ws_json = try allocator.dupe(u8, "[]");
        errdefer allocator.free(ws_json);
        const win_json = try allocator.dupe(u8, "[]");
        errdefer allocator.free(win_json);
        const audio_json = try allocator.dupe(u8, "null");
        errdefer allocator.free(audio_json);
        const bl_json = try allocator.dupe(u8, "null");
        errdefer allocator.free(bl_json);
        const tray_json = try allocator.dupe(u8, "[]");
        errdefer allocator.free(tray_json);

        const pushed_ws = try allocator.dupe(u8, "[]");
        errdefer allocator.free(pushed_ws);
        const pushed_win = try allocator.dupe(u8, "[]");
        errdefer allocator.free(pushed_win);
        const pushed_audio = try allocator.dupe(u8, "null");
        errdefer allocator.free(pushed_audio);
        const pushed_bl = try allocator.dupe(u8, "null");
        errdefer allocator.free(pushed_bl);
        const pushed_tray = try allocator.dupe(u8, "[]");
        errdefer allocator.free(pushed_tray);

        self.* = .{
            .allocator = allocator,
            .io = io,
            .ws_json = ws_json,
            .win_json = win_json,
            .audio_json = audio_json,
            .bl_json = bl_json,
            .tray_json = tray_json,
            .pushed_ws = pushed_ws,
            .pushed_win = pushed_win,
            .pushed_audio = pushed_audio,
            .pushed_bl = pushed_bl,
            .pushed_tray = pushed_tray,
        };
        return self;
    }

    pub fn deinit(self: *Store) void {
        self.stop();
        self.allocator.free(self.ws_json);
        self.allocator.free(self.win_json);
        self.allocator.free(self.audio_json);
        self.allocator.free(self.bl_json);
        self.allocator.free(self.tray_json);
        self.allocator.free(self.pushed_ws);
        self.allocator.free(self.pushed_win);
        self.allocator.free(self.pushed_audio);
        self.allocator.free(self.pushed_bl);
        self.allocator.free(self.pushed_tray);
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
        const json = try serializeWorkspaces(self.allocator, workspaces);
        errdefer self.allocator.free(json);
        self.replaceSlot(&self.ws_json, json);
    }

    pub fn setWindows(self: *Store, windows: []const Window) !void {
        const json = try serializeWindows(self.allocator, windows);
        errdefer self.allocator.free(json);
        self.replaceSlot(&self.win_json, json);
    }

    pub fn setAudio(self: *Store, audio: ?Audio) !void {
        const json = try serializeAudio(self.allocator, audio);
        errdefer self.allocator.free(json);
        self.replaceSlot(&self.audio_json, json);
    }

    pub fn setBacklight(self: *Store, bl: ?Backlight) !void {
        const json = try serializeBacklight(self.allocator, bl);
        errdefer self.allocator.free(json);
        self.replaceSlot(&self.bl_json, json);
    }

    pub fn setTrayJson(self: *Store, json: []const u8) !void {
        const copy = try self.allocator.dupe(u8, json);
        errdefer self.allocator.free(copy);
        self.replaceSlot(&self.tray_json, copy);
    }

    /// Non-blocking callback safe to invoke from tray.zig's thread.
    pub fn markTrayDirty(self: *Store) void {
        self.mutex.lock(self.io) catch return;
        self.tray_dirty = true;
        self.has_changes = true;
        self.cond.signal(self.io);
        self.mutex.unlock(self.io);
    }

    fn replaceSlot(self: *Store, slot: *[]u8, new_json: []u8) void {
        self.mutex.lock(self.io) catch {
            self.allocator.free(new_json);
            return;
        };
        defer self.mutex.unlock(self.io);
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
            self.replaceSlot(&self.tray_json, json);
        }
    }

    /// Return full state JSON (caller owns returned slice).
    pub fn fullStateJson(self: *Store, allocator: Allocator) ![]u8 {
        self.refreshTrayIfDirty();

        self.mutex.lock(self.io) catch return error.LockFailed;
        defer self.mutex.unlock(self.io);

        return std.fmt.allocPrint(
            allocator,
            "{{\"workspaces\":{s},\"windows\":{s},\"audio\":{s},\"backlight\":{s},\"tray\":{s}}}",
            .{ self.ws_json, self.win_json, self.audio_json, self.bl_json, self.tray_json },
        );
    }

    /// Build a patch JSON containing ONLY keys that differ from `pushed_*`,
    /// and update `pushed_*` to match. Returns null if nothing changed.
    pub fn takePatchJson(self: *Store, allocator: Allocator) !?[]u8 {
        self.refreshTrayIfDirty();

        self.mutex.lock(self.io) catch return error.LockFailed;
        defer self.mutex.unlock(self.io);

        self.has_changes = false;

        var buf: std.ArrayList(u8) = .empty;
        errdefer buf.deinit(allocator);
        var count: usize = 0;

        const fields = [_]struct {
            name: []const u8,
            cur: *[]u8,
            pushed: *[]u8,
        }{
            .{ .name = "workspaces", .cur = &self.ws_json, .pushed = &self.pushed_ws },
            .{ .name = "windows", .cur = &self.win_json, .pushed = &self.pushed_win },
            .{ .name = "audio", .cur = &self.audio_json, .pushed = &self.pushed_audio },
            .{ .name = "backlight", .cur = &self.bl_json, .pushed = &self.pushed_bl },
            .{ .name = "tray", .cur = &self.tray_json, .pushed = &self.pushed_tray },
        };

        // Pre-check whether anything actually differs before allocating.
        var any_diff = false;
        for (fields) |f| {
            if (!std.mem.eql(u8, f.cur.*, f.pushed.*)) {
                any_diff = true;
                break;
            }
        }
        if (!any_diff) return null;

        try buf.append(allocator, '{');
        for (fields) |f| {
            if (std.mem.eql(u8, f.cur.*, f.pushed.*)) continue;
            const new_pushed = try self.allocator.dupe(u8, f.cur.*);
            if (count > 0) {
                buf.append(allocator, ',') catch |err| {
                    self.allocator.free(new_pushed);
                    return err;
                };
            }
            buf.append(allocator, '"') catch |err| {
                self.allocator.free(new_pushed);
                return err;
            };
            buf.appendSlice(allocator, f.name) catch |err| {
                self.allocator.free(new_pushed);
                return err;
            };
            buf.appendSlice(allocator, "\":") catch |err| {
                self.allocator.free(new_pushed);
                return err;
            };
            buf.appendSlice(allocator, f.cur.*) catch |err| {
                self.allocator.free(new_pushed);
                return err;
            };
            self.allocator.free(f.pushed.*);
            f.pushed.* = new_pushed;
            count += 1;
        }
        try buf.append(allocator, '}');
        return try buf.toOwnedSlice(allocator);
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
    try store.setAudio(.{ .volume = 45, .muted = false, .headphone = true });
    const p1 = (try store.takePatchJson(alloc)).?;
    defer alloc.free(p1);
    try std.testing.expectEqualStrings(
        "{\"audio\":{\"volume\":45,\"muted\":false,\"headphone\":true}}",
        p1,
    );

    // Setting identical audio produces no patch.
    try store.setAudio(.{ .volume = 45, .muted = false, .headphone = true });
    try std.testing.expect((try store.takePatchJson(alloc)) == null);

    // Setting audio to null produces {"audio":null}.
    try store.setAudio(null);
    const p2 = (try store.takePatchJson(alloc)).?;
    defer alloc.free(p2);
    try std.testing.expectEqualStrings("{\"audio\":null}", p2);

    // Full state always has all five keys.
    const full = try store.fullStateJson(alloc);
    defer alloc.free(full);
    try std.testing.expectEqualStrings(
        "{\"workspaces\":[],\"windows\":[],\"audio\":null,\"backlight\":null,\"tray\":[]}",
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
