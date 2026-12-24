//! Tailscale: whether this computer is connected, and which of the network's other devices are.
//!
//! Its service, tailscaled, answers HTTP on a local socket. One connection stays open and gets a
//! line whenever something changes; the lines aren't read, only answered by asking for the whole
//! status again. Runs on the worker loop, since that waits for the answer.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c = std.c;
const linux = std.os.linux;
const Listener = @import("sysinfo.zig").Listener;
const os = @import("os.zig");

const default_socket = "/run/tailscale/tailscaled.sock";
/// NotifyInitialState, NotifyPeerChanges and NotifyPeerPatches, from Tailscale's `ipn` package.
const subscribe_request = request("watch-ipn-bus?mask=36866");
const status_request = request("status");
/// Changes come in bursts.
const settle_ms = 200;
/// To look again when the socket's folder can't be watched.
const retry_ms = 30_000;

/// HTTP 1.0, so that the answer isn't in chunks and ends with the connection.
fn request(comptime what: []const u8) []const u8 {
    return "GET /localapi/v0/" ++ what ++ " HTTP/1.0\r\nHost: local-tailscaled.sock\r\n\r\n";
}

pub const State = struct {
    connected: bool = false,
    /// tailscaled's own word for it: "Running", "Stopped", "NeedsLogin", "Starting" and so on.
    /// Null if it isn't running.
    status: ?[]const u8 = null,
    network: ?[]const u8 = null,
    name: ?[]const u8 = null,
    address: ?[]const u8 = null,
    /// The network's other devices that are connected, by name.
    devices: []const Device = &.{},
    /// How many aren't.
    offline: u32 = 0,
};

pub const Device = struct {
    name: []const u8,
    /// Like "linux", "android" or "iOS".
    os: []const u8,
    address: ?[]const u8,
    /// This computer's internet traffic goes through it.
    exit_node: bool,

    fn before(_: void, a: Device, b: Device) bool {
        return std.ascii.lessThanIgnoreCase(a.name, b.name);
    }
};

/// The parts of the answer that are of interest, in Tailscale's own spelling.
const Status = struct {
    BackendState: []const u8,
    Self: ?Computer = null,
    CurrentTailnet: ?struct { Name: []const u8 = "" } = null,
    Peer: ?std.json.ArrayHashMap(Computer) = null,

    const Computer = struct {
        HostName: []const u8 = "",
        DNSName: []const u8 = "",
        OS: []const u8 = "",
        TailscaleIPs: ?[]const []const u8 = null,
        Online: bool = false,
        ExitNode: bool = false,

        /// As in Tailscale's own list. Phones all call themselves "localhost".
        fn name(self: Computer) []const u8 {
            const first = std.mem.sliceTo(self.DNSName, '.');
            return if (first.len > 0) first else self.HostName;
        }

        fn address(self: Computer) ?[]const u8 {
            const list = self.TailscaleIPs orelse return null;
            return if (list.len > 0) list[0] else null;
        }
    };
};

fn parse(arena: Allocator, json: []const u8) !State {
    const status = try std.json.parseFromSliceLeaky(Status, arena, json, .{ .ignore_unknown_fields = true });
    var state: State = .{
        .connected = std.mem.eql(u8, status.BackendState, "Running"),
        .status = status.BackendState,
    };
    if (status.CurrentTailnet) |network| state.network = network.Name;
    if (status.Self) |self| {
        state.name = self.name();
        state.address = self.address();
    }
    // Without a connection, what it knows about the others is old.
    if (!state.connected) return state;
    var devices: std.ArrayList(Device) = .empty;
    if (status.Peer) |peers| for (peers.map.values()) |peer| {
        if (!peer.Online) {
            state.offline += 1;
            continue;
        }
        try devices.append(arena, .{ .name = peer.name(), .os = peer.OS, .address = peer.address(), .exit_node = peer.ExitNode });
    };
    std.mem.sort(Device, devices.items, {}, Device.before);
    state.devices = devices.items;
    return state;
}

pub const Watcher = struct {
    allocator: Allocator,
    io: std.Io,
    listener: Listener,
    socket: [:0]const u8 = default_socket,
    /// Has something to read whenever something changed. -1 while tailscaled isn't running.
    changes: c_int = -1,
    /// Watches for the socket to be created, meanwhile.
    created: c_int = -1,
    /// When to connect or, if connected, to ask for the status. At first, at once.
    at: ?i64 = 0,

    pub fn deinit(self: *Watcher) void {
        self.close(&self.changes);
        self.close(&self.created);
    }

    fn close(_: *Watcher, fd: *c_int) void {
        if (fd.* >= 0) _ = c.close(fd.*);
        fd.* = -1;
    }

    /// Someone started or stopped looking.
    pub fn watch(self: *Watcher, watched: bool) void {
        if (watched and self.changes >= 0) self.refresh();
    }

    pub fn pollfds(self: *const Watcher) [2]std.posix.pollfd {
        return .{ os.readable(self.changes), os.readable(self.created) };
    }

    pub fn deadline(self: *const Watcher) ?i64 {
        return self.at;
    }

    pub fn step(self: *Watcher, fds: []const std.posix.pollfd, now: i64) void {
        if (fds[0].revents != 0) {
            var buf: [16 * 1024]u8 = undefined;
            if (c.read(self.changes, &buf, buf.len) <= 0) self.close(&self.changes);
            self.at = self.at orelse now + settle_ms;
        }
        // The socket's file exists a moment before the service listens on it.
        if (fds[1].revents != 0 and os.drain(self.created)) self.at = now + settle_ms;
        if (now < self.at orelse return) return;
        self.at = null;
        if (self.changes < 0) self.connect(now);
        self.refresh();
    }

    /// Subscribe, or wait for the service to start.
    fn connect(self: *Watcher, now: i64) void {
        // Watch before looking, so a service starting in between isn't missed.
        if (self.created < 0) self.created = os.inotify();
        const dir = std.fs.path.dirname(self.socket).?;
        const watching = self.watchFolder(dir) or self.watchFolder(std.fs.path.dirname(dir) orelse "/");
        self.changes = self.ask(subscribe_request) catch {
            if (!watching) self.at = now + retry_ms;
            return;
        };
        self.close(&self.created);
    }

    fn watchFolder(self: *Watcher, path: []const u8) bool {
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        const z = std.fmt.bufPrintSentinel(&buf, "{s}", .{path}, 0) catch return false;
        return os.addWatch(self.created, z, linux.IN.CREATE | linux.IN.MOVED_TO);
    }

    fn refresh(self: *Watcher) void {
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        const state: ?State = self.read(arena.allocator()) catch |err| switch (err) {
            // Not installed, or never started since the computer was.
            error.FileNotFound => null,
            else => .{},
        };
        self.listener.send(.{ .tailscale = state });
    }

    fn read(self: *Watcher, arena: Allocator) !State {
        const fd = try self.ask(status_request);
        defer _ = c.close(fd);
        const stream: std.Io.net.Stream = .{ .socket = .{ .handle = fd, .address = undefined } };
        var buf: [4096]u8 = undefined;
        var reader = stream.reader(self.io, &buf);
        const answer = try reader.interface.allocRemaining(arena, .limited(8 * 1024 * 1024));
        const body = std.mem.indexOf(u8, answer, "\r\n\r\n") orelse return error.BadAnswer;
        const head: std.http.Client.Response.Head = try .parse(answer[0 .. body + 4]);
        if (head.status != .ok) return error.BadAnswer;
        return parse(arena, answer[body + 4 ..]);
    }

    /// Send a request. The answer can be read from the descriptor returned.
    fn ask(self: *Watcher, text: []const u8) !c_int {
        const address: std.Io.net.UnixAddress = try .init(self.socket);
        const stream = try address.connect(self.io);
        errdefer stream.close(self.io);
        // It answers in about a millisecond. Should it hang, don't hang with it.
        const limit: c.timeval = .{ .sec = 2, .usec = 0 };
        _ = c.setsockopt(stream.socket.handle, c.SOL.SOCKET, c.SO.RCVTIMEO, &limit, @sizeOf(c.timeval));
        var buf: [256]u8 = undefined;
        var writer = stream.writer(self.io, &buf);
        try writer.interface.writeAll(text);
        try writer.interface.flush();
        return stream.socket.handle;
    }
};

const example =
    \\{"Version":"1","BackendState":"Running","Self":{"HostName":"Laptop","DNSName":"laptop.example.ts.net.","OS":"linux","TailscaleIPs":["100.64.0.1","fd7a::1"],"Online":true},
    \\ "CurrentTailnet":{"Name":"me@example.com","MagicDNSSuffix":"example.ts.net"},
    \\ "Peer":{"a":{"HostName":"server","DNSName":"","OS":"linux","TailscaleIPs":["100.64.0.3"],"Online":true,"ExitNode":true},
    \\         "b":{"HostName":"localhost","DNSName":"phone.example.ts.net.","OS":"android","TailscaleIPs":null,"Online":true},
    \\         "c":{"HostName":"old","DNSName":"old.example.ts.net.","OS":"linux","TailscaleIPs":["100.64.0.4"],"Online":false}}}
;

test "parse lists the connected devices by name" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const state = try parse(arena.allocator(), example);
    try std.testing.expect(state.connected);
    try std.testing.expectEqualStrings("laptop", state.name.?);
    try std.testing.expectEqualStrings("100.64.0.1", state.address.?);
    try std.testing.expectEqual(1, state.offline);
    try std.testing.expectEqual(2, state.devices.len);
    try std.testing.expectEqualStrings("phone", state.devices[0].name);
    try std.testing.expectEqual(null, state.devices[0].address);
    try std.testing.expectEqualStrings("server", state.devices[1].name);
    try std.testing.expect(state.devices[1].exit_node);

    const stopped = try parse(arena.allocator(), "{\"BackendState\":\"Stopped\",\"Peer\":null}");
    try std.testing.expect(!stopped.connected and stopped.devices.len == 0);
}

/// Stands in for tailscaled.
const Service = struct {
    server: std.Io.net.Server,
    subscriber: ?std.Io.net.Stream = null,

    fn start(path: []const u8) !Service {
        const address: std.Io.net.UnixAddress = try .init(path);
        return .{ .server = try address.listen(std.testing.io, .{}) };
    }

    fn stop(self: *Service) void {
        if (self.subscriber) |s| s.close(std.testing.io);
        self.server.deinit(std.testing.io);
    }

    fn say(stream: std.Io.net.Stream, text: []const u8) !void {
        var writer = stream.writer(std.testing.io, &.{});
        try writer.interface.writeAll(text);
    }

    /// Answer requests until `count` statuses have been asked for.
    fn serve(self: *Service, count: usize, body: []const u8) !void {
        const io = std.testing.io;
        var left = count;
        while (left > 0) {
            const stream = try self.server.accept(io);
            var buf: [512]u8 = undefined;
            var reader = stream.reader(io, &buf);
            const line = try reader.interface.takeDelimiterInclusive('\n');
            const subscribe = std.mem.indexOf(u8, line, "watch-ipn-bus") != null;
            while ((try reader.interface.takeDelimiterInclusive('\n')).len > 2) {}
            try say(stream, "HTTP/1.0 200 OK\r\nContent-Type: application/json\r\n\r\n");
            if (subscribe) {
                self.subscriber = stream;
                continue;
            }
            try say(stream, body);
            stream.close(io);
            left -= 1;
        }
    }
};

test "the watcher follows the service as it starts, changes and stops" {
    const aerogel = @import("aerogel");
    const io = std.testing.io;
    const Seen = struct {
        mutex: std.Io.Mutex = .init,
        /// 'n'ull, 'o'ff, 'c'onnected.
        last: u8 = '?',

        fn onEvent(ctx: ?*anyopaque, event: @import("sysinfo.zig").Event) void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            const state = event.tailscale;
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);
            self.last = if (state) |s| (if (s.connected) 'c' else 'o') else 'n';
        }

        fn expect(self: *@This(), wanted: u8) !void {
            for (0..300) |_| {
                {
                    self.mutex.lockUncancelable(io);
                    defer self.mutex.unlock(io);
                    if (self.last == wanted) return;
                }
                try std.Io.sleep(io, .fromMilliseconds(10), .awake);
            }
            std.debug.print("waited for '{c}', have '{c}'\n", .{ wanted, self.last });
            return error.Timeout;
        }
    };

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&buf, ".zig-cache/tmp/{s}/s", .{tmp.sub_path}, 0);

    var seen: Seen = .{};
    var loop: aerogel.Tasks = try .init(std.testing.allocator, io);
    defer loop.deinit();
    var watcher: Watcher = .{
        .allocator = std.testing.allocator,
        .io = io,
        .listener = .{ .ctx = &seen, .on_event = Seen.onEvent },
        .socket = path,
    };
    defer watcher.deinit();
    defer loop.remove(&watcher);
    try loop.add(.init(&watcher));
    try loop.start();
    try seen.expect('n');

    var service: Service = try .start(path);
    // Once on connecting, and once for the subscription's first answer.
    try service.serve(2, example);
    try seen.expect('c');
    try Service.say(service.subscriber.?, "{\"State\":4}\n");
    try service.serve(1, "{\"BackendState\":\"Stopped\"}");
    try seen.expect('o');
    try Service.say(service.subscriber.?, "{\"State\":6}\n");
    try service.serve(1, example);
    try seen.expect('c');

    service.stop();
    try seen.expect('o');
    try tmp.dir.deleteFile(io, "s");
    service = try .start(path);
    defer service.stop();
    try service.serve(2, example);
    try seen.expect('c');
}
