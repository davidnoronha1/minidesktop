//! Sound devices and playback streams. `pactl subscribe` reports changes.

const std = @import("std");
const Allocator = std.mem.Allocator;
const aerogel = @import("aerogel");
const AppIcons = aerogel.utils.icons.AppIcons;
const c = std.c;
const linux = std.os.linux;
const Listener = @import("sysinfo.zig").Listener;
const spawn = @import("spawn.zig");
const os = @import("os.zig");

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
    playback: []const Playback = &.{},
};

pub const Playback = struct {
    index: u32,
    label: []const u8,
    media: ?[]const u8,
    icon_names: [3]?[]const u8,
    icon: ?[]const u8 = null,
    volume: ?u32,
    muted: bool,
    volume_writable: bool,
};

const Properties = std.json.ArrayHashMap(std.json.Value);

const Volume = std.json.ArrayHashMap(struct { value_percent: []const u8 = "0%" });

/// An absent or empty channel list is distinct from a stream at 0%.
fn loudestPercent(volume: ?Volume) ?u32 {
    const channels = (volume orelse return null).map.values();
    if (channels.len == 0) return null;
    var max: u32 = 0;
    for (channels) |channel| {
        const text = std.mem.trim(u8, channel.value_percent, " %");
        max = @max(max, std.fmt.parseInt(u32, text, 10) catch 0);
    }
    return max;
}

/// The fields read from `pactl -f json list sinks|sources`.
const Node = struct {
    name: []const u8 = "",
    description: []const u8 = "",
    mute: bool = false,
    volume: Volume = .{},
    active_port: ?[]const u8 = null,
    properties: Properties = .{},

    /// An active port takes precedence over device metadata.
    fn isHeadphone(self: Node) bool {
        if (self.active_port) |port| return mentionsHeadphone(port);
        for ([_][]const u8{ "device.form_factor", "device.icon_name", "api.bluez5.icon" }) |key| {
            const value = property(self.properties, key) orelse continue;
            if (mentionsHeadphone(value)) return true;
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
            .volume = loudestPercent(node.volume) orelse 0,
            .muted = node.mute,
            .default = std.mem.eql(u8, node.name, default),
            .headphone = node.isHeadphone(),
        });
    }
    return list.items;
}

fn property(properties: Properties, key: []const u8) ?[]const u8 {
    const value = properties.map.get(key) orelse return null;
    if (value != .string) return null;
    const name = std.mem.trim(u8, value.string, " \t\r\n");
    return if (name.len > 0) name else null;
}

/// Turn pactl's sink inputs into independently adjustable playback streams.
pub fn parsePlayback(arena: Allocator, json: []const u8) ![]Playback {
    const Stream = struct {
        index: u32,
        mute: bool = false,
        volume: ?Volume = null,
        volume_writable: bool = true,
        properties: Properties = .{},
    };
    const streams = try std.json.parseFromSliceLeaky([]const Stream, arena, json, .{ .ignore_unknown_fields = true });
    const playback = try arena.alloc(Playback, streams.len);
    for (streams, playback) |stream, *item| {
        const props = stream.properties;
        const media = property(props, "media.name");
        const binary = property(props, "application.process.binary");
        const label = property(props, "application.name") orelse
            binary orelse media orelse
            try std.fmt.allocPrint(arena, "Playback stream {d}", .{stream.index});
        item.* = .{
            .index = stream.index,
            .label = label,
            .media = if (std.mem.eql(u8, media orelse "", label)) null else media,
            .icon_names = .{
                property(props, "application.icon_name"),
                property(props, "application.id"),
                binary,
            },
            .volume = loudestPercent(stream.volume),
            .muted = stream.mute,
            .volume_writable = stream.volume_writable,
        };
    }
    return playback;
}

/// pactl translates its events, and some versions write JSON numbers with a decimal comma.
const plain = [_][]const u8{ "env", "LC_ALL=C.UTF-8", "LANGUAGE=", "pactl" };

/// A server that has stopped answering must not hold up everything else.
const query = [_][]const u8{ "timeout", "3" } ++ plain;

/// True if any complete event in the batch might change the audio state.
pub fn isRelevantPactlEvent(events: []const u8) bool {
    for ([_][]const u8{ "on sink #", "on source #", "on server #", "on card #", "on sink-input #" }) |needle| {
        if (std.mem.indexOf(u8, events, needle) != null) return true;
    }
    return false;
}

fn listJson(arena: Allocator, io: std.Io, kind: []const u8) ![]const u8 {
    return spawn.runCapture(arena, io, &(query ++ .{ "-f", "json", "list", kind }), 1024 * 1024);
}

fn readDevices(arena: Allocator, io: std.Io, comptime kind: []const u8) ![]Device {
    const default = try spawn.runCapture(arena, io, &(query ++ .{"get-default-" ++ kind}), 1024);
    return parseDevices(arena, try listJson(arena, io, kind ++ "s"), default);
}

fn readPlayback(arena: Allocator, io: std.Io) ![]Playback {
    return parsePlayback(arena, try listJson(arena, io, "sink-inputs"));
}

/// Resolve each playback stream's first valid client-supplied icon name into a `data:` URL.
/// Rejects path traversal and absolute paths since Pulse/PipeWire clients supply these strings.
pub fn resolvePlaybackIcons(app_icons: *AppIcons, playback: []Playback) void {
    for (playback) |*stream| {
        for (stream.icon_names) |name| {
            const candidate = name orelse continue;
            if (candidate.len > std.fs.max_name_bytes or
                std.mem.indexOfAny(u8, candidate, "/\\") != null or
                std.mem.indexOf(u8, candidate, "..") != null) continue;
            const id = if (std.mem.endsWith(u8, candidate, ".desktop"))
                candidate[0 .. candidate.len - ".desktop".len]
            else
                candidate;
            if (app_icons.get(id)) |icon| {
                stream.icon = icon;
                break;
            }
        }
    }
}

pub const Direction = enum { output, input };

fn deviceName(direction: Direction, name: ?[]const u8) ?[]const u8 {
    const device = name orelse return if (direction == .output) "@DEFAULT_SINK@" else "@DEFAULT_SOURCE@";
    // Reject names pactl could interpret as options.
    return if (device.len == 0 or device[0] == '-') null else device;
}

pub fn setDefault(allocator: Allocator, direction: Direction, name: []const u8) void {
    const device = deviceName(direction, name) orelse return;
    const command = if (direction == .output) "set-default-sink" else "set-default-source";
    aerogel.utils.spawnDetached(allocator, &.{ "pactl", command, device }) catch {};
}

pub fn toggleMute(allocator: Allocator, direction: Direction, name: ?[]const u8) void {
    const device = deviceName(direction, name) orelse return;
    const command = if (direction == .output) "set-sink-mute" else "set-source-mute";
    aerogel.utils.spawnDetached(allocator, &.{ "pactl", command, device, "toggle" }) catch {};
}

fn changeVolume(allocator: Allocator, direction: Direction, name: ?[]const u8, value: []const u8) void {
    const device = deviceName(direction, name) orelse return;
    const command = if (direction == .output) "set-sink-volume" else "set-source-volume";
    aerogel.utils.spawnDetached(allocator, &.{ "pactl", command, device, value }) catch {};
}

pub fn setVolume(allocator: Allocator, direction: Direction, name: ?[]const u8, percent: i32) void {
    var buf: [8]u8 = undefined;
    changeVolume(allocator, direction, name, volumeArg(&buf, percent));
}

fn volumeArg(buf: *[8]u8, value: i32) []const u8 {
    return std.fmt.bufPrint(buf, "{d}%", .{std.math.clamp(value, 0, 150)}) catch unreachable;
}

fn pactlPlayback(allocator: Allocator, command: []const u8, index: u32, value: []const u8) void {
    var buf: [10]u8 = undefined;
    const id = std.fmt.bufPrint(&buf, "{d}", .{index}) catch unreachable;
    aerogel.utils.spawnDetached(allocator, &.{ "pactl", command, id, value }) catch {};
}

pub fn setPlaybackVolume(allocator: Allocator, index: u32, value: i32) void {
    var buf: [8]u8 = undefined;
    pactlPlayback(allocator, "set-sink-input-volume", index, volumeArg(&buf, value));
}

pub fn togglePlaybackMute(allocator: Allocator, index: u32) void {
    pactlPlayback(allocator, "set-sink-input-mute", index, "toggle");
}

/// Prefer wpctl for its 100% limit. Fall back to pactl without WirePlumber.
pub fn stepVolume(allocator: Allocator, io: std.Io, delta: i32) void {
    if (delta == 0) return;
    const path = if (std.c.getenv("PATH")) |p| std.mem.span(p) else null;
    const wpctl = aerogel.utils.findProgram(allocator, io, path, "wpctl") catch
        return changeVolume(allocator, .output, null, if (delta > 0) "+5%" else "-5%");
    defer allocator.free(wpctl);
    const step = if (delta > 0) "5%+" else "5%-";
    aerogel.utils.spawnDetached(allocator, &.{ wpctl, "set-volume", "-l", "1.0", "@DEFAULT_AUDIO_SINK@", step }) catch {};
}

pub const Watcher = struct {
    allocator: Allocator,
    io: std.Io,
    listener: Listener,
    app_icons: ?AppIcons = null,
    /// `pactl subscribe`, while there is a server.
    child: ?std.process.Child = null,
    /// The part of an event line read so far.
    pending: std.ArrayList(u8) = .empty,
    /// First try immediately. After a disconnect, wait for the server.
    next: enum { subscribe, look_for_server } = .subscribe,
    at: ?i64 = 0,
    /// Watches for the server's socket to be created.
    inotify: c_int = -1,

    pub fn init(allocator: Allocator, io: std.Io, listener: Listener, icons: ?*const aerogel.utils.icons.Icons) Watcher {
        return .{
            .allocator = allocator,
            .io = io,
            .listener = listener,
            .app_icons = if (icons) |dir| .{ .allocator = allocator, .icons = dir } else null,
        };
    }

    pub fn deinit(self: *Watcher) void {
        if (self.child) |*child| child.kill(self.io);
        self.stopLooking();
        self.pending.deinit(self.allocator);
        if (self.app_icons) |*cache| cache.deinit();
    }

    fn refresh(self: *Watcher) void {
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        self.listener.send(.{ .audio = self.readState(arena.allocator()) });
    }

    fn readState(self: *Watcher, arena: Allocator) ?State {
        const outputs = readDevices(arena, self.io, "sink") catch return null;
        const inputs = readDevices(arena, self.io, "source") catch &.{};
        const playback: []Playback = readPlayback(arena, self.io) catch &.{};
        if (self.app_icons) |*cache| resolvePlaybackIcons(cache, playback);
        return .{ .outputs = outputs, .inputs = inputs, .playback = playback };
    }

    pub fn pollfds(self: *const Watcher) [1]std.posix.pollfd {
        const fd = if (self.child) |child| child.stdout.?.handle else self.inotify;
        return .{os.readable(fd)};
    }

    pub fn deadline(self: *const Watcher) ?i64 {
        return self.at;
    }

    pub fn step(self: *Watcher, fds: []const std.posix.pollfd, now: i64) void {
        if (fds[0].revents != 0) {
            if (self.child) |*child| {
                self.readEvents(fds[0].fd) catch {
                    child.kill(self.io);
                    self.child = null;
                    self.ended(now);
                };
                return;
            }
            // The socket can appear just before the server starts listening.
            if (os.drain(self.inotify)) self.at = now + 200;
        }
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
        self.refresh();
    }

    fn ended(self: *Watcher, now: i64) void {
        self.refresh();
        // Avoid a tight loop if pactl repeatedly exits.
        self.next = .look_for_server;
        self.at = now + 1000;
    }

    /// Wait for the local socket to appear, or retry periodically for remote servers.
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

        if (self.inotify < 0) self.inotify = os.inotify();
        // Watch before looking, so a server starting in between isn't missed. The folder
        // may not exist yet either.
        const watching = os.addWatch(self.inotify, runtime_dir.?, linux.IN.CREATE);
        _ = os.addWatch(self.inotify, pulse_dir, linux.IN.CREATE);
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

    fn readEvents(self: *Watcher, fd: c_int) !void {
        var buf: [4096]u8 = undefined;
        const n = c.read(fd, &buf, buf.len);
        if (n < 0 and c.errno(n) == .INTR) return;
        if (n <= 0) return error.SubscriptionEnded;
        try self.pending.appendSlice(self.allocator, buf[0..@intCast(n)]);

        // Match the whole batch once, keeping any unfinished line for the next read.
        const end = std.mem.lastIndexOfScalar(u8, self.pending.items, '\n') orelse return;
        const changed = isRelevantPactlEvent(self.pending.items[0..end]);
        self.pending.replaceRangeAssumeCapacity(0, end + 1, &.{});
        if (changed) self.refresh();
    }
};
