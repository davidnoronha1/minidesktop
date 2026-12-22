const std = @import("std");
const Allocator = std.mem.Allocator;
const state_mod = @import("state.zig");
const spawn_mod = @import("spawn.zig");

/// The fields md-bar reads from `pactl -f json list sinks|sources`.
const Node = struct {
    name: []const u8 = "",
    description: []const u8 = "",
    mute: bool = false,
    volume: std.json.ArrayHashMap(Channel) = .{},
    active_port: ?[]const u8 = null,
    properties: std.json.ArrayHashMap(std.json.Value) = .{},

    const Channel = struct { value_percent: []const u8 = "0%" };

    /// Loudest channel, in percent.
    fn percent(self: Node) u32 {
        var max: u32 = 0;
        for (self.volume.map.values()) |channel| {
            const text = std.mem.trim(u8, channel.value_percent, " %");
            max = @max(max, std.fmt.parseInt(u32, text, 10) catch 0);
        }
        return max;
    }

    /// The active port decides; without one, the device's own description of itself.
    fn isHeadphone(self: Node) bool {
        if (self.active_port) |port| return mentionsHeadphone(port);
        for ([_][]const u8{ "device.form_factor", "device.icon_name", "api.bluez5.icon" }) |key| {
            const value = self.properties.map.get(key) orelse continue;
            if (value == .string and mentionsHeadphone(value.string)) return true;
        }
        return false;
    }
};

fn mentionsHeadphone(text: []const u8) bool {
    return std.ascii.findIgnoreCase(text, "headphone") != null or
        std.ascii.findIgnoreCase(text, "headset") != null;
}

/// Turn pactl's JSON list into devices, leaving out the monitor sources of outputs.
/// Everything returned lives in `arena`.
pub fn parseDevices(arena: Allocator, json: []const u8, default_name: []const u8) ![]state_mod.AudioDevice {
    const nodes = try std.json.parseFromSliceLeaky([]const Node, arena, json, .{ .ignore_unknown_fields = true });
    const default = std.mem.trim(u8, default_name, " \t\r\n");
    var list: std.ArrayList(state_mod.AudioDevice) = .empty;
    for (nodes) |node| {
        if (std.mem.endsWith(u8, node.name, ".monitor")) continue;
        try list.append(arena, .{
            .name = node.name,
            .label = if (node.description.len > 0) node.description else node.name,
            .volume = node.percent(),
            .muted = node.mute,
            .default = std.mem.eql(u8, node.name, default),
            .headphone = node.isHeadphone(),
        });
    }
    return list.items;
}

/// True if a `pactl subscribe` event line might change a device's volume, mute, port or the defaults.
pub fn isRelevantPactlEvent(line: []const u8) bool {
    for ([_][]const u8{ "on sink #", "on source #", "on server #", "on card #" }) |needle| {
        if (std.mem.indexOf(u8, line, needle) != null) return true;
    }
    return false;
}

fn readDevices(arena: Allocator, io: std.Io, kind: []const u8, default_cmd: []const u8) ![]state_mod.AudioDevice {
    const default = try spawn_mod.runCapture(arena, io, &.{ "pactl", default_cmd }, 1024);
    const json = try spawn_mod.runCapture(arena, io, &.{ "pactl", "-f", "json", "list", kind }, 1024 * 1024);
    return parseDevices(arena, json, default);
}

fn publish(allocator: Allocator, io: std.Io, store: *state_mod.Store) void {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const outputs = readDevices(a, io, "sinks", "get-default-sink") catch {
        store.setAudio(null) catch {};
        return;
    };
    const inputs = readDevices(a, io, "sources", "get-default-source") catch &.{};
    store.setAudio(.{ .outputs = outputs, .inputs = inputs }) catch {};
}

pub const Direction = enum { output, input };

/// `name` is a device from the state, or a `@DEFAULT_..@` alias. Anything that pactl could
/// read as an option is refused.
fn validName(name: []const u8) bool {
    return name.len > 0 and name[0] != '-';
}

fn pactl(allocator: Allocator, verb: []const u8, direction: Direction, name: []const u8, value: ?[]const u8) void {
    if (!validName(name)) return;
    var buf: [32]u8 = undefined;
    const noun = if (direction == .output) "sink" else "source";
    const command = if (std.mem.eql(u8, verb, "default"))
        std.fmt.bufPrint(&buf, "set-default-{s}", .{noun}) catch return
    else
        std.fmt.bufPrint(&buf, "set-{s}-{s}", .{ noun, verb }) catch return;
    const argv = [_][]const u8{ "pactl", command, name, value orelse "" };
    spawn_mod.spawnDetached(allocator, argv[0..if (value == null) 3 else 4]) catch {};
}

pub fn setVolume(allocator: Allocator, direction: Direction, name: []const u8, percent: i32) void {
    var buf: [8]u8 = undefined;
    const value = std.fmt.bufPrint(&buf, "{d}%", .{std.math.clamp(percent, 0, 150)}) catch return;
    pactl(allocator, "volume", direction, name, value);
}

pub fn toggleMute(allocator: Allocator, direction: Direction, name: []const u8) void {
    pactl(allocator, "mute", direction, name, "toggle");
}

pub fn setDefault(allocator: Allocator, direction: Direction, name: []const u8) void {
    pactl(allocator, "default", direction, name, null);
}

/// Scroll on the bar. wpctl stops at 100%, which `pactl set-sink-volume +5%` would not.
pub fn stepVolume(allocator: Allocator, delta: i32) void {
    if (delta == 0) return;
    const step = if (delta > 0) "5%+" else "5%-";
    spawn_mod.spawnDetached(allocator, &.{ "wpctl", "set-volume", "-l", "1.0", "@DEFAULT_AUDIO_SINK@", step }) catch {};
}

pub const Watcher = struct {
    allocator: Allocator,
    io: std.Io,
    store: *state_mod.Store,
    stopping: std.atomic.Value(bool) = .init(false),
    child_pid: std.atomic.Value(std.c.pid_t) = .init(-1),
    thread: ?std.Thread = null,

    pub fn start(allocator: Allocator, io: std.Io, store: *state_mod.Store) !*Watcher {
        const self = try allocator.create(Watcher);
        errdefer allocator.destroy(self);
        self.* = .{
            .allocator = allocator,
            .io = io,
            .store = store,
        };
        self.thread = try std.Thread.spawn(.{}, runLoop, .{self});
        return self;
    }

    pub fn stop(self: *Watcher) void {
        self.stopping.store(true, .release);
        const pid = self.child_pid.load(.acquire);
        if (pid > 0) {
            _ = std.c.kill(pid, .TERM);
        }
        if (self.thread) |t| {
            t.join();
            self.thread = null;
        }
        self.allocator.destroy(self);
    }

    fn refresh(self: *Watcher) void {
        publish(self.allocator, self.io, self.store);
    }

    /// At login the bar can start before the audio server, and the server can be restarted:
    /// subscribe again whenever the subscription ends.
    fn runLoop(self: *Watcher) void {
        while (!self.stopping.load(.acquire)) {
            self.refresh();
            self.follow();
            // In short steps, so stop() isn't kept waiting.
            var waited: u32 = 0;
            while (waited < 2000 and !self.stopping.load(.acquire)) : (waited += 100) {
                std.Io.sleep(self.io, .{ .nanoseconds = 100 * std.time.ns_per_ms }, .awake) catch return;
            }
        }
    }

    /// Refresh on every relevant event until `pactl subscribe` ends.
    fn follow(self: *Watcher) void {
        var child = std.process.spawn(self.io, .{
            .argv = &.{ "pactl", "subscribe" },
            .stdin = .ignore,
            .stdout = .pipe,
            .stderr = .ignore,
        }) catch return;

        if (child.id) |id| self.child_pid.store(id, .release);
        defer {
            self.child_pid.store(-1, .release);
            if (self.stopping.load(.acquire)) {
                child.kill(self.io);
            } else {
                _ = child.wait(self.io) catch {};
            }
        }

        const stdout = child.stdout orelse return;
        var pending: std.ArrayList(u8) = .empty;
        defer pending.deinit(self.allocator);

        var buf: [4096]u8 = undefined;
        // What changed while there was no subscription.
        self.refresh();
        while (!self.stopping.load(.acquire)) {
            const n = std.c.read(stdout.handle, &buf, buf.len);
            if (n < 0) {
                if (std.c.errno(n) == .INTR) continue;
                break;
            }
            if (n == 0) break;

            pending.appendSlice(self.allocator, buf[0..@intCast(n)]) catch break;
            var offset: usize = 0;
            var need_refresh = false;
            while (std.mem.indexOfScalarPos(u8, pending.items, offset, '\n')) |nl| {
                const line = pending.items[offset..nl];
                offset = nl + 1;
                if (isRelevantPactlEvent(line)) need_refresh = true;
            }
            if (offset > 0) {
                const rem = pending.items.len - offset;
                std.mem.copyForwards(u8, pending.items[0..rem], pending.items[offset..]);
                pending.shrinkRetainingCapacity(rem);
            }
            if (need_refresh) self.refresh();
        }
    }
};

test "parseDevices reads volume, mute, default and headphone, and drops monitors" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const json =
        \\[{"name":"usb","description":"USB","mute":false,"active_port":"analog-output",
        \\  "volume":{"front-left":{"value_percent":"40%"},"front-right":{"value_percent":"153%"}},
        \\  "properties":{"device.icon_name":"audio-headset"}},
        \\ {"name":"bt","description":"Buds","mute":true,"volume":{},
        \\  "properties":{"device.form_factor":"headset"}},
        \\ {"name":"usb.monitor","description":"Monitor of USB"}]
    ;
    const list = try parseDevices(arena.allocator(), json, "bt\n");
    try std.testing.expectEqual(@as(usize, 2), list.len);
    try std.testing.expectEqual(@as(u32, 153), list[0].volume);
    try std.testing.expect(!list[0].headphone and !list[0].default);
    try std.testing.expect(list[1].headphone and list[1].default and list[1].muted);
}

test "isRelevantPactlEvent filters events" {
    try std.testing.expect(isRelevantPactlEvent("Event 'change' on sink #57"));
    try std.testing.expect(isRelevantPactlEvent("Event 'new' on source #3"));
    try std.testing.expect(!isRelevantPactlEvent("Event 'new' on source-output #3"));
    try std.testing.expect(!isRelevantPactlEvent("Event 'new' on client #12"));
}
