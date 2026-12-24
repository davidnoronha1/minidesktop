const std = @import("std");
const Allocator = std.mem.Allocator;
const aerogel = @import("aerogel");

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
};

/// The page's state, one JSON value each. The names are the ones the page sees; those from
/// `audio` on are sysinfo's topics.
pub const Key = enum { workspaces, windows, tray, audio, backlight, bluetooth, keyboard, power, tailscale, usage, activity };
const keys = std.meta.fieldNames(Key);

fn emptyValue(key: Key) []const u8 {
    return switch (key) {
        .workspaces, .windows, .tray => "[]",
        else => "null",
    };
}

pub const PushFn = *const fn (ctx: ?*anyopaque, patch_json: []const u8) void;

/// Bursts of changes are pushed together (one frame).
const push_delay_ms = 16;

/// Holds each key's JSON, and pushes the ones that changed as one JSON object. May be used from
/// any thread.
pub const Store = struct {
    allocator: Allocator,
    io: std.Io,
    mutex: std.Io.Mutex = .init,

    /// Latest serialized value of each top-level key (served by GET /_md/state).
    current: [keys.len][]u8,
    /// Last value pushed over the bridge (for exact diffing and A->B->A suppression).
    pushed: [keys.len][]u8,

    push: ?Push = null,

    /// `push` is called on `loop`.
    pub const Push = struct { loop: *aerogel.Tasks, ctx: ?*anyopaque, push: PushFn };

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
        if (self.push) |to| to.loop.remove(self);
        for (self.current) |v| self.allocator.free(v);
        for (self.pushed) |v| self.allocator.free(v);
        self.allocator.destroy(self);
    }

    pub fn set(self: *Store, key: Key, value: anytype) !void {
        self.replace(key, try std.json.Stringify.valueAlloc(self.allocator, value, .{}));
    }

    pub fn setJson(self: *Store, key: Key, json: []const u8) !void {
        self.replace(key, try self.allocator.dupe(u8, json));
    }

    /// Takes ownership of `new_json`.
    fn replace(self: *Store, key: Key, new_json: []u8) void {
        {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            const slot = &self.current[@backingInt(key)];
            if (std.mem.eql(u8, slot.*, new_json)) return self.allocator.free(new_json);
            self.allocator.free(slot.*);
            slot.* = new_json;
        }
        if (self.push) |to| to.loop.postOnce(self, pushChanges, push_delay_ms) catch {};
    }

    fn pushChanges(self: *Store) void {
        const patch = (self.takePatchJson(self.allocator) catch null) orelse return;
        defer self.allocator.free(patch);
        self.push.?.push(self.push.?.ctx, patch);
    }

    /// Return full state JSON (caller owns returned slice).
    pub fn fullStateJson(self: *Store, allocator: Allocator) ![]u8 {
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
        self.mutex.lock(self.io) catch return error.LockFailed;
        defer self.mutex.unlock(self.io);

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
        "{\"workspaces\":[],\"windows\":[],\"tray\":[],\"audio\":null,\"backlight\":null,\"bluetooth\":null,\"keyboard\":null,\"power\":null,\"tailscale\":null,\"usage\":null,\"activity\":null}",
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

    try store.set(.workspaces, &[_]Workspace{
        .{ .id = 1, .idx = 1, .name = null, .output = "eDP-1", .active = true, .focused = true },
    });
    try store.set(.windows, &[_]Window{
        .{ .id = 7, .title = "Term", .app_id = "foot", .icon = null, .focused = true, .workspace_id = 1 },
    });
    const patch = (try store.takePatchJson(alloc)).?;
    defer alloc.free(patch);
    try std.testing.expectEqualStrings(
        "{\"workspaces\":[{\"id\":1,\"idx\":1,\"name\":null,\"output\":\"eDP-1\",\"active\":true,\"focused\":true}],\"windows\":[{\"id\":7,\"title\":\"Term\",\"app_id\":\"foot\",\"icon\":null,\"focused\":true,\"workspace_id\":1}]}",
        patch,
    );
}
