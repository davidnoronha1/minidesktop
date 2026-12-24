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

pub fn parse(arena: Allocator, json: []const u8) !State {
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
