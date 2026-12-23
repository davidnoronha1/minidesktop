//! Wi-Fi, wired and VPN through NetworkManager: state and actions are `nmcli`, changes are
//! noticed with `nmcli monitor`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c = std.c;
const state_mod = @import("state.zig");
const spawn_mod = @import("spawn.zig");

/// NetworkManager reports one change as several lines; refresh once it has been quiet this long.
const quiet_ms = 300;
/// ...but don't wait forever while they keep coming.
const max_reads = 30;
/// Signal strength changes are not announced.
const signal_every_ms = 30_000;

/// The C locale keeps the words we compare ("yes", "connected") untranslated.
const nmcli = [_][]const u8{ "env", "LC_ALL=C.UTF-8", "nmcli" };

pub const Action = enum { connect, up, down, forget };

pub fn isUuid(text: []const u8) bool {
    if (text.len != 36) return false;
    for (text, 0..) |ch, i| {
        const dash = i == 8 or i == 13 or i == 18 or i == 23;
        if (if (dash) ch != '-' else !std.ascii.isHex(ch)) return false;
    }
    return true;
}

/// The fields of one line of `nmcli -t`, where ':' and '\' in a value are escaped by '\'.
fn fields(arena: Allocator, line: []const u8) ![]const []const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    var field: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < line.len) : (i += 1) {
        if (line[i] == ':') {
            try list.append(arena, try field.toOwnedSlice(arena));
            continue;
        }
        if (line[i] == '\\' and i + 1 < line.len) i += 1;
        try field.append(arena, line[i]);
    }
    try list.append(arena, try field.toOwnedSlice(arena));
    return list.items;
}

const Profile = struct {
    name: []const u8,
    uuid: []const u8,
    type: []const u8,
    active: bool,
    /// For Wi-Fi profiles; the profile's name need not match it.
    ssid: []const u8 = "",
};

/// `nmcli -t -f NAME,UUID,TYPE,ACTIVE connection show`
fn parseProfiles(arena: Allocator, text: []const u8) ![]Profile {
    var list: std.ArrayList(Profile) = .empty;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const f = try fields(arena, line);
        if (f.len < 4 or !isUuid(f[1])) continue;
        try list.append(arena, .{ .name = f[0], .uuid = f[1], .type = f[2], .active = std.mem.eql(u8, f[3], "yes") });
    }
    return list.items;
}

/// `nmcli -g connection.uuid,802-11-wireless.ssid connection show UUID...`: two lines each,
/// with blank lines between.
fn addSsids(arena: Allocator, profiles: []Profile, text: []const u8) !void {
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |uuid| {
        const ssid = lines.next() orelse break;
        for (profiles) |*p| {
            if (std.mem.eql(u8, p.uuid, uuid)) p.ssid = (try fields(arena, ssid))[0];
        }
    }
}

fn networkOrder(_: void, a: state_mod.WifiNetwork, b: state_mod.WifiNetwork) bool {
    if (a.active != b.active) return a.active;
    if ((a.uuid != null) != (b.uuid != null)) return a.uuid != null;
    if (a.signal != b.signal) return a.signal > b.signal;
    return std.ascii.lessThanIgnoreCase(a.ssid, b.ssid);
}

/// `nmcli -t -f IN-USE,SIGNAL,SECURITY,SSID device wifi list`: one entry per access point,
/// merged here into one per name.
fn parseNetworks(arena: Allocator, text: []const u8, profiles: []const Profile) ![]state_mod.WifiNetwork {
    var list: std.ArrayList(state_mod.WifiNetwork) = .empty;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    next: while (lines.next()) |line| {
        const f = try fields(arena, line);
        // Hidden networks have no name to show; other bytes than UTF-8 can't go to the page.
        if (f.len < 4 or f[3].len == 0 or !std.unicode.utf8ValidateSlice(f[3])) continue;
        const active = std.mem.eql(u8, f[0], "*");
        const strength = std.fmt.parseInt(u8, f[1], 10) catch 0;
        for (list.items) |*known| {
            if (!std.mem.eql(u8, known.ssid, f[3])) continue;
            // The access point in use speaks for the network, else the strongest.
            if (active or (!known.active and strength > known.signal)) known.signal = strength;
            known.active = known.active or active;
            continue :next;
        }
        const security: state_mod.WifiSecurity = if (f[2].len == 0 or std.mem.eql(u8, f[2], "--"))
            .open
        else if (std.mem.indexOf(u8, f[2], "802.1X") != null)
            .enterprise
        else
            .password;
        var network: state_mod.WifiNetwork = .{ .ssid = f[3], .signal = strength, .active = active, .security = security };
        for (profiles) |p| {
            if (!std.mem.eql(u8, p.ssid, f[3])) continue;
            network.uuid = p.uuid;
            if (p.active) break;
        }
        try list.append(arena, network);
    }
    std.mem.sort(state_mod.WifiNetwork, list.items, {}, networkOrder);
    return list.items;
}

const Request = struct {
    action: Action,
    /// The network name for `connect`, else a connection's UUID.
    target_buf: [36]u8 = undefined,
    target_len: usize,
    password_buf: [65]u8 = undefined,
    password_len: usize = 0,

    fn target(self: *const Request) []const u8 {
        return self.target_buf[0..self.target_len];
    }
};

pub const Watcher = struct {
    allocator: Allocator,
    io: std.Io,
    store: *state_mod.Store,
    stopping: std.atomic.Value(bool) = .init(false),
    child_pid: std.atomic.Value(c.pid_t) = .init(-1),
    thread: ?std.Thread = null,

    /// Orders publishing: held while nmcli is read, so never taken by the HTTP server.
    mutex: std.Io.Mutex = .init,
    /// Guards `busy` and `failure`, and is only ever held briefly.
    action_mutex: std.Io.Mutex = .init,
    busy: ?Request = null,
    failure: ?[]const u8 = null,
    scanning: std.atomic.Value(bool) = .init(false),
    workers: std.atomic.Value(u32) = .init(0),

    pub fn start(allocator: Allocator, io: std.Io, store: *state_mod.Store) !*Watcher {
        const self = try allocator.create(Watcher);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .io = io, .store = store };
        self.thread = try std.Thread.spawn(.{}, runLoop, .{self});
        return self;
    }

    pub fn stop(self: *Watcher) void {
        self.stopping.store(true, .release);
        const pid = self.child_pid.load(.acquire);
        if (pid > 0) _ = c.kill(pid, .TERM);
        if (self.thread) |t| t.join();
        // Bounded by the `timeout` around the slow commands.
        while (self.workers.load(.acquire) != 0) {
            std.Io.sleep(self.io, .{ .nanoseconds = 50 * std.time.ns_per_ms }, .awake) catch break;
        }
        self.allocator.destroy(self);
    }

    pub fn setWifi(self: *Watcher, on: bool) void {
        spawn_mod.spawnDetached(self.allocator, &(nmcli ++ .{ "radio", "wifi", if (on) "on" else "off" })) catch {};
    }

    pub fn scan(self: *Watcher) void {
        if (self.scanning.swap(true, .acq_rel)) return;
        _ = self.workers.fetchAdd(1, .acq_rel);
        const thread = std.Thread.spawn(.{}, runScan, .{self}) catch {
            _ = self.workers.fetchSub(1, .acq_rel);
            self.scanning.store(false, .release);
            return;
        };
        thread.detach();
    }

    /// Run one action at a time on its own thread; requests made meanwhile are ignored.
    /// Returns at once.
    pub fn act(self: *Watcher, action: Action, target: []const u8, password: []const u8) !void {
        var request: Request = .{ .action = action, .target_len = target.len };
        const valid = if (action == .connect) target.len > 0 and target.len <= 32 else isUuid(target);
        if (!valid or std.mem.indexOfScalar(u8, target, 0) != null) return error.InvalidTarget;
        // The password is one line on nmcli's standard input.
        if (password.len > 64 or std.mem.indexOfAny(u8, password, "\r\n\x00") != null) return error.InvalidPassword;
        @memcpy(request.target_buf[0..target.len], target);
        @memcpy(request.password_buf[0..password.len], password);
        request.password_len = password.len;
        {
            self.action_mutex.lockUncancelable(self.io);
            defer self.action_mutex.unlock(self.io);
            if (self.busy != null) return;
            self.busy = request;
            self.failure = null;
        }
        _ = self.workers.fetchAdd(1, .acq_rel);
        const thread = std.Thread.spawn(.{}, runAction, .{ self, request }) catch |err| {
            _ = self.workers.fetchSub(1, .acq_rel);
            self.action_mutex.lockUncancelable(self.io);
            defer self.action_mutex.unlock(self.io);
            self.busy = null;
            return err;
        };
        thread.detach();
    }

    fn read(self: *Watcher, arena: Allocator, args: []const []const u8) ![]u8 {
        const argv = try std.mem.concat(arena, []const u8, &.{ &nmcli, args });
        return spawn_mod.runCapture(arena, self.io, argv, 512 * 1024);
    }

    fn profiles(self: *Watcher, arena: Allocator) ![]Profile {
        const list = try parseProfiles(arena, try self.read(arena, &.{ "-t", "-f", "NAME,UUID,TYPE,ACTIVE", "connection", "show" }));
        var argv: std.ArrayList([]const u8) = .empty;
        try argv.appendSlice(arena, &.{ "-g", "connection.uuid,802-11-wireless.ssid", "connection", "show" });
        const head = argv.items.len;
        for (list) |p| {
            if (std.mem.eql(u8, p.type, "802-11-wireless")) try argv.append(arena, p.uuid);
        }
        if (argv.items.len > head) try addSsids(arena, list, try self.read(arena, argv.items));
        return list;
    }

    /// Run a command that may take long, typing `input` at its prompt.
    fn run(self: *Watcher, args: []const []const u8, input: []const u8) bool {
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const argv = std.mem.concat(arena.allocator(), []const u8, &.{
            &.{ "timeout", "40" }, &nmcli, &.{ "--ask", "--wait", "30" }, args,
        }) catch return false;
        var child = std.process.spawn(self.io, .{ .argv = argv, .stdin = .pipe, .stdout = .ignore, .stderr = .ignore }) catch return false;
        if (child.stdin) |pipe| {
            // Short enough for the pipe's buffer. Closing it ends any second prompt.
            if (input.len > 0) {
                _ = c.write(pipe.handle, input.ptr, input.len);
                _ = c.write(pipe.handle, "\n", 1);
            }
            _ = c.close(pipe.handle);
            child.stdin = null;
        }
        const term = child.wait(self.io) catch return false;
        return term == .exited and term.exited == 0;
    }

    /// Join a network, through its saved profile if there is one.
    fn connect(self: *Watcher, ssid: []const u8, password: []const u8) bool {
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const before = self.profiles(arena.allocator()) catch return false;
        for (before) |p| {
            if (std.mem.eql(u8, p.ssid, ssid)) return self.run(&.{ "connection", "up", "uuid", p.uuid }, password);
        }
        if (self.run(&.{ "device", "wifi", "connect", ssid }, password)) return true;
        // nmcli keeps the profile of a failed attempt, wrong password and all.
        const after = self.profiles(arena.allocator()) catch return false;
        added: for (after) |p| {
            if (!std.mem.eql(u8, p.ssid, ssid)) continue;
            for (before) |old| if (std.mem.eql(u8, old.uuid, p.uuid)) continue :added;
            _ = self.run(&.{ "connection", "delete", "uuid", p.uuid }, "");
        }
        return false;
    }

    fn runAction(self: *Watcher, request: Request) void {
        defer _ = self.workers.fetchSub(1, .acq_rel);
        // Show "Working…".
        self.refresh();
        const target = request.target();
        const ok = switch (request.action) {
            .connect => self.connect(target, request.password_buf[0..request.password_len]),
            .up => self.run(&.{ "connection", "up", "uuid", target }, ""),
            .down => self.run(&.{ "connection", "down", "uuid", target }, ""),
            .forget => self.run(&.{ "connection", "delete", "uuid", target }, ""),
        };
        {
            self.action_mutex.lockUncancelable(self.io);
            defer self.action_mutex.unlock(self.io);
            self.busy = null;
            self.failure = if (ok) null else switch (request.action) {
                .connect => "Could not connect. Check the password; to change a saved one, forget the network first.",
                .up => "Could not connect. Settings may show why.",
                .down => "Could not disconnect.",
                .forget => "Could not forget the connection.",
            };
        }
        self.refresh();
    }

    fn runScan(self: *Watcher) void {
        defer _ = self.workers.fetchSub(1, .acq_rel);
        self.refresh();
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        // Returns when the scan is done. It fails if one ran a moment ago, which is as good.
        _ = self.read(arena.allocator(), &.{ "--wait", "15", "-t", "-f", "SSID", "device", "wifi", "list", "--rescan", "yes" }) catch {};
        self.scanning.store(false, .release);
        self.refresh();
    }

    fn snapshot(self: *Watcher, arena: Allocator) !state_mod.Network {
        const general = try fields(arena, std.mem.trimEnd(u8, try self.read(arena, &.{ "-t", "-f", "WIFI,CONNECTIVITY", "general" }), "\n"));
        if (general.len < 2) return error.UnexpectedOutput;
        const list = try self.profiles(arena);
        var network: state_mod.Network = .{
            .enabled = std.mem.eql(u8, general[0], "enabled"),
            .connectivity = general[1],
        };

        var devices = std.mem.tokenizeScalar(u8, try self.read(arena, &.{ "-t", "-f", "TYPE", "device" }), '\n');
        while (devices.next()) |kind| {
            if (std.mem.eql(u8, kind, "wifi")) network.wifi = true;
        }
        if (network.wifi and network.enabled) {
            const text = try self.read(arena, &.{ "-t", "-f", "IN-USE,SIGNAL,SECURITY,SSID", "device", "wifi", "list", "--rescan", "no" });
            network.networks = try parseNetworks(arena, text, list);
        }

        var wired: std.ArrayList(state_mod.Connection) = .empty;
        var vpns: std.ArrayList(state_mod.Connection) = .empty;
        for (list) |p| {
            const entry: state_mod.Connection = .{ .uuid = p.uuid, .name = p.name, .active = p.active };
            if (std.mem.eql(u8, p.type, "802-3-ethernet")) {
                try wired.append(arena, entry);
            } else if (std.mem.eql(u8, p.type, "vpn") or std.mem.eql(u8, p.type, "wireguard")) {
                try vpns.append(arena, entry);
            }
        }
        network.wired = wired.items;
        network.vpns = vpns.items;
        return network;
    }

    fn refresh(self: *Watcher) void {
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();

        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        var network = self.snapshot(arena.allocator()) catch {
            self.store.setNetwork(null) catch {};
            return;
        };
        network.scanning = self.scanning.load(.acquire);
        var busy: Request = undefined;
        {
            self.action_mutex.lockUncancelable(self.io);
            defer self.action_mutex.unlock(self.io);
            if (self.busy) |request| {
                busy = request;
                network.busy = busy.target();
            }
            network.failure = self.failure;
        }
        self.store.setNetwork(network) catch {};
    }

    fn runLoop(self: *Watcher) void {
        self.refresh();

        var child = std.process.spawn(self.io, .{
            .argv = &(nmcli ++ .{"monitor"}),
            .stdin = .ignore,
            .stdout = .pipe,
            .stderr = .ignore,
        }) catch return;
        if (child.id) |id| self.child_pid.store(id, .release);
        defer {
            self.child_pid.store(-1, .release);
            child.kill(self.io);
        }
        const stdout = child.stdout orelse return;

        var fds = [1]std.posix.pollfd{.{ .fd = stdout.handle, .events = std.posix.POLL.IN, .revents = 0 }};
        var buf: [4096]u8 = undefined;
        var reads: u32 = 0;
        while (!self.stopping.load(.acquire)) {
            const ready = c.poll(&fds, fds.len, if (reads > 0) quiet_ms else signal_every_ms);
            if (ready < 0) continue;
            if (ready > 0) {
                if (c.read(stdout.handle, &buf, buf.len) <= 0) break;
                reads += 1;
                if (reads < max_reads) continue;
            }
            self.refresh();
            reads = 0;
        }
    }
};

test "fields undoes nmcli's escaping" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const f = try fields(arena.allocator(), "*:a\\:b\\\\c::d");
    try std.testing.expectEqual(@as(usize, 4), f.len);
    try std.testing.expectEqualStrings("a:b\\c", f[1]);
    try std.testing.expectEqualStrings("", f[2]);
}

test "isUuid" {
    try std.testing.expect(isUuid("ee49f263-0bf3-48cd-b996-2a4e95f46845"));
    try std.testing.expect(!isUuid("ee49f263-0bf3-48cd-b996-2a4e95f4684"));
    try std.testing.expect(!isUuid("--help-0bf3-48cd-b996-2a4e95f46845xx"));
}

test "parseNetworks merges access points and finds saved profiles by SSID" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const uuid = "ee49f263-0bf3-48cd-b996-2a4e95f46845";
    const profiles = try parseProfiles(a, "My phone:" ++ uuid ++ ":802-11-wireless:no\n");
    try addSsids(a, profiles, uuid ++ "\nPhone\n");
    const list = try parseNetworks(a,
        \\ :90:WPA2:Cafe
        \\ :40:WPA2:Phone
        \\*:30:WPA2:Home
        \\ :80:WPA2:Home
        \\ :20::Free
        \\ :10:WPA2 802.1X:Work
        \\ :99:WPA2:
    , profiles);
    try std.testing.expectEqual(@as(usize, 5), list.len);
    try std.testing.expectEqualStrings("Home", list[0].ssid);
    try std.testing.expectEqual(@as(u8, 30), list[0].signal);
    try std.testing.expectEqualStrings("Phone", list[1].ssid);
    try std.testing.expectEqualStrings(uuid, list[1].uuid.?);
    try std.testing.expectEqual(state_mod.WifiSecurity.open, list[3].security);
    try std.testing.expectEqual(state_mod.WifiSecurity.enterprise, list[4].security);
}
