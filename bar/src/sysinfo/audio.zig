//! Sound devices. `pactl subscribe` reports changes, and `pactl` then reads the devices.

const std = @import("std");
const Allocator = std.mem.Allocator;
const aerogel = @import("aerogel");
const c = std.c;
const linux = std.os.linux;
const Listener = @import("sysinfo.zig").Listener;
const spawn = @import("spawn.zig");
const wake = @import("wake.zig");

pub const Device = struct {
    name: []const u8,
    label: []const u8,
    volume: u32,
    muted: bool,
    default: bool,
    headphone: bool,
};

pub const State = struct {
    outputs: []const Device = &.{},
    inputs: []const Device = &.{},
};

/// The fields read from `pactl -f json list sinks|sources`.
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
pub fn parseDevices(arena: Allocator, json: []const u8, default_name: []const u8) ![]Device {
    const nodes = try std.json.parseFromSliceLeaky([]const Node, arena, json, .{ .ignore_unknown_fields = true });
    const default = std.mem.trim(u8, default_name, " \t\r\n");
    var list: std.ArrayList(Device) = .empty;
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

/// pactl translates its events, and some versions write JSON numbers with a decimal comma.
const plain = [_][]const u8{ "env", "LC_ALL=C.UTF-8", "LANGUAGE=", "pactl" };

/// A server that has stopped answering must not hold up everything else.
const query = [_][]const u8{ "timeout", "3" } ++ plain;

/// True if a `pactl subscribe` event line might change a device's volume, mute, port or the defaults.
pub fn isRelevantPactlEvent(line: []const u8) bool {
    for ([_][]const u8{ "on sink #", "on source #", "on server #", "on card #" }) |needle| {
        if (std.mem.indexOf(u8, line, needle) != null) return true;
    }
    return false;
}

fn readDevices(arena: Allocator, io: std.Io, kind: []const u8, default_cmd: []const u8) ![]Device {
    const default = try spawn.runCapture(arena, io, &(query ++ .{default_cmd}), 1024);
    const json = try spawn.runCapture(arena, io, &(query ++ .{ "-f", "json", "list", kind }), 1024 * 1024);
    return parseDevices(arena, json, default);
}

fn read(arena: Allocator, io: std.Io) ?State {
    return .{
        .outputs = readDevices(arena, io, "sinks", "get-default-sink") catch return null,
        .inputs = readDevices(arena, io, "sources", "get-default-source") catch &.{},
    };
}

pub const Direction = enum { output, input };

pub fn pactl(allocator: Allocator, verb: []const u8, direction: Direction, device: ?[]const u8, value: ?[]const u8) void {
    const name = device orelse if (direction == .output) "@DEFAULT_SINK@" else "@DEFAULT_SOURCE@";
    // Not something pactl could read as an option.
    if (name.len == 0 or name[0] == '-') return;
    var buf: [32]u8 = undefined;
    const noun = if (direction == .output) "sink" else "source";
    const command = if (std.mem.eql(u8, verb, "default"))
        std.fmt.bufPrint(&buf, "set-default-{s}", .{noun}) catch return
    else
        std.fmt.bufPrint(&buf, "set-{s}-{s}", .{ noun, verb }) catch return;
    const argv = [_][]const u8{ "pactl", command, name, value orelse "" };
    spawn.spawnDetached(allocator, argv[0..if (value == null) 3 else 4]) catch {};
}

pub fn setVolume(allocator: Allocator, direction: Direction, name: ?[]const u8, percent: i32) void {
    var buf: [8]u8 = undefined;
    const value = std.fmt.bufPrint(&buf, "{d}%", .{std.math.clamp(percent, 0, 150)}) catch return;
    pactl(allocator, "volume", direction, name, value);
}

/// Up or down a little. wpctl stops at 100%, which `pactl set-sink-volume +5%` does not, but it
/// only comes with WirePlumber.
pub fn stepVolume(allocator: Allocator, io: std.Io, delta: i32) void {
    if (delta == 0) return;
    const path = if (std.c.getenv("PATH")) |p| std.mem.span(p) else null;
    if (aerogel.utils.findProgram(allocator, io, path, "wpctl")) |found| allocator.free(found) else |_| return pactl(allocator, "volume", .output, null, if (delta > 0) "+5%" else "-5%");
    const step = if (delta > 0) "5%+" else "5%-";
    spawn.spawnDetached(allocator, &.{ "wpctl", "set-volume", "-l", "1.0", "@DEFAULT_AUDIO_SINK@", step }) catch {};
}

pub const Watcher = struct {
    allocator: Allocator,
    io: std.Io,
    listener: Listener,
    /// `pactl subscribe`, while there is a server.
    child: ?std.process.Child = null,
    /// The part of an event line read so far.
    pending: std.ArrayList(u8) = .empty,
    /// Without a subscription: what to do at `at`.
    next: enum { subscribe, look_for_server } = .subscribe,
    at: ?i64 = 0,
    /// Watches for the server's socket to be created.
    inotify: c_int = -1,

    pub fn init(allocator: Allocator, io: std.Io, listener: Listener) Watcher {
        return .{ .allocator = allocator, .io = io, .listener = listener };
    }

    pub fn deinit(self: *Watcher) void {
        if (self.child) |*child| child.kill(self.io);
        self.stopLooking();
        self.pending.deinit(self.allocator);
    }

    fn refresh(self: *Watcher) void {
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        self.listener.send(.{ .audio = read(arena.allocator(), self.io) });
    }

    pub fn pollfds(self: *const Watcher) [2]std.posix.pollfd {
        const stdout = if (self.child) |child| child.stdout.?.handle else -1;
        return .{ wake.readable(stdout), wake.readable(self.inotify) };
    }

    pub fn deadline(self: *const Watcher) ?i64 {
        return self.at;
    }

    /// At login this can start before the audio server, and the server can be restarted:
    /// subscribe again whenever the subscription ends.
    pub fn step(self: *Watcher, fds: []const std.posix.pollfd, now: i64) void {
        if (fds[0].revents != 0) self.readEvents(now);
        // The socket's file exists a moment before the server listens on it.
        if (fds[1].revents != 0 and wake.drain(self.inotify)) self.at = now + 200;
        const at = self.at orelse return;
        if (now < at) return;
        self.at = null;
        switch (self.next) {
            .subscribe => self.subscribe(now),
            .look_for_server => self.lookForServer(now),
        }
    }

    fn subscribe(self: *Watcher, now: i64) void {
        self.stopLooking();
        self.pending.clearRetainingCapacity();
        self.child = std.process.spawn(self.io, .{
            .argv = &(plain ++ .{"subscribe"}),
            .stdin = .ignore,
            .stdout = .pipe,
            .stderr = .ignore,
        }) catch return self.ended(now);
        // What changed while there was no subscription.
        self.refresh();
    }

    fn ended(self: *Watcher, now: i64) void {
        // Nothing, if the server has gone.
        self.refresh();
        // Not at once, should the subscription keep failing by itself.
        self.next = .look_for_server;
        self.at = now + 1000;
    }

    /// Subscribe once the server answers on its socket; until then sleep until it is created.
    fn lookForServer(self: *Watcher, now: i64) void {
        var address: linux.sockaddr.un = .{ .path = @splat(0) };
        var path_buf: [address.path.len]u8 = undefined;
        // A server elsewhere has no file to watch.
        const runtime_dir = if (c.getenv("PULSE_SERVER") == null) c.getenv("XDG_RUNTIME_DIR") else null;
        const pulse_dir = pulsePaths(runtime_dir, &path_buf, &address.path) orelse {
            self.next = .subscribe;
            self.at = now + 5000;
            return;
        };

        if (self.inotify < 0) self.inotify = wake.inotify();
        // Watch before looking, so a server starting in between isn't missed. The folder
        // may not exist yet either.
        const watching = wake.addWatch(self.inotify, runtime_dir.?, linux.IN.CREATE);
        _ = wake.addWatch(self.inotify, pulse_dir, linux.IN.CREATE);
        if (answers(&address)) return self.subscribe(now);
        self.at = if (watching) null else now + 5000;
    }

    fn stopLooking(self: *Watcher) void {
        if (self.inotify >= 0) _ = c.close(self.inotify);
        self.inotify = -1;
    }

    /// The folder of the server's socket, and the socket itself (zero-terminated).
    fn pulsePaths(runtime_dir: ?[*:0]const u8, dir: []u8, socket: []u8) ?[:0]const u8 {
        const base = std.mem.span(runtime_dir orelse return null);
        _ = std.fmt.bufPrintSentinel(socket, "{s}/pulse/native", .{base}, 0) catch return null;
        return std.fmt.bufPrintSentinel(dir, "{s}/pulse", .{base}, 0) catch null;
    }

    fn answers(address: *const linux.sockaddr.un) bool {
        const fd = c.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
        if (fd < 0) return false;
        defer _ = c.close(fd);
        return linux.errno(linux.connect(fd, @ptrCast(address), @sizeOf(linux.sockaddr.un))) == .SUCCESS;
    }

    /// Read what `pactl subscribe` has written, and refresh if any of it matters.
    fn readEvents(self: *Watcher, now: i64) void {
        const child = &(self.child orelse return);
        var buf: [4096]u8 = undefined;
        const n = c.read(child.stdout.?.handle, &buf, buf.len);
        if (n < 0 and c.errno(n) == .INTR) return;
        const kept = n > 0 and if (self.pending.appendSlice(self.allocator, buf[0..@intCast(n)])) |_| true else |_| false;
        if (!kept) {
            child.kill(self.io);
            self.child = null;
            return self.ended(now);
        }

        var offset: usize = 0;
        var need_refresh = false;
        while (std.mem.indexOfScalarPos(u8, self.pending.items, offset, '\n')) |nl| {
            if (isRelevantPactlEvent(self.pending.items[offset..nl])) need_refresh = true;
            offset = nl + 1;
        }
        self.pending.replaceRangeAssumeCapacity(0, offset, &.{});
        if (need_refresh) self.refresh();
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
