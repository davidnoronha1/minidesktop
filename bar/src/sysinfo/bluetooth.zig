//! Bluetooth through BlueZ: the device list comes from `busctl`, changes are noticed with
//! `gdbus monitor`, and actions run `bluetoothctl`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c = std.c;
const Listener = @import("sysinfo.zig").Listener;
const spawn = @import("spawn.zig");
const earbuds = @import("vendor/nothing_earbuds.zig");
const wake = @import("wake.zig");

pub const Device = struct {
    mac: []const u8,
    name: []const u8,
    icon: []const u8 = "",
    paired: bool = false,
    connected: bool = false,
    battery: ?u8 = null,
    /// Left, right and case, for earbuds that report them.
    parts: ?earbuds.Parts = null,
    /// Speaks the earbud protocol.
    has_parts: bool = false,
};

pub const State = struct {
    powered: bool,
    discovering: bool,
    devices: []const Device,
    /// Address of the device an action is running for.
    busy: ?[]const u8 = null,
    /// Why the last action failed.
    failure: ?[]const u8 = null,
};

/// Before listening again, should the listener end: D-Bus was restarted, say.
const retry_ms = 5_000;

/// BlueZ sends a burst of signals for one change; refresh once it has been quiet this long.
const quiet_ms = 250;
/// ...but never wait longer than this while signals keep coming (RSSI during a scan).
const max_wait_ms = 1500;

pub const Action = enum { connect, disconnect, pair, remove };

/// Accept only `XX:XX:XX:XX:XX:XX`, so nothing else reaches bluetoothctl's arguments.
pub fn isAddress(text: []const u8) bool {
    if (text.len != 17) return false;
    for (text, 0..) |ch, i| {
        const ok = if (i % 3 == 2) ch == ':' else std.ascii.isHex(ch);
        if (!ok) return false;
    }
    return true;
}

const Property = struct { data: std.json.Value = .null };
const Properties = std.json.ArrayHashMap(Property);
const Interfaces = std.json.ArrayHashMap(Properties);
const Reply = struct { data: []const std.json.ArrayHashMap(Interfaces) };

fn boolProp(props: Properties, name: []const u8) bool {
    const p = props.map.get(name) orelse return false;
    return p.data == .bool and p.data.bool;
}

fn stringProp(props: Properties, name: []const u8) ?[]const u8 {
    const p = props.map.get(name) orelse return null;
    return if (p.data == .string) p.data.string else null;
}

fn hasUuid(props: Properties, uuid: []const u8) bool {
    const p = props.map.get("UUIDs") orelse return false;
    if (p.data != .array) return false;
    for (p.data.array.items) |item| {
        if (item == .string and std.ascii.eqlIgnoreCase(item.string, uuid)) return true;
    }
    return false;
}

fn deviceOrder(_: void, a: Device, b: Device) bool {
    if (a.connected != b.connected) return a.connected;
    if (a.paired != b.paired) return a.paired;
    return std.ascii.lessThanIgnoreCase(a.name, b.name);
}

/// Parse `busctl --json=short call org.bluez / ... GetManagedObjects`.
/// Null when there is no adapter. Everything returned lives in `arena`.
pub fn parseObjects(arena: Allocator, json: []const u8) !?State {
    const reply = try std.json.parseFromSliceLeaky(Reply, arena, json, .{ .ignore_unknown_fields = true });
    if (reply.data.len == 0) return null;

    var adapter: ?Properties = null;
    var devices: std.ArrayList(Device) = .empty;
    for (reply.data[0].map.values()) |interfaces| {
        if (interfaces.map.get("org.bluez.Adapter1")) |props| {
            if (adapter == null) adapter = props;
        }
        const props = interfaces.map.get("org.bluez.Device1") orelse continue;
        const mac = stringProp(props, "Address") orelse continue;
        const paired = boolProp(props, "Paired");
        const connected = boolProp(props, "Connected");
        // A scan turns up many nameless beacons; they can't be told apart, so leave them out.
        const name = stringProp(props, "Name") orelse if (paired) mac else continue;
        var battery: ?u8 = null;
        if (interfaces.map.get("org.bluez.Battery1")) |bat| {
            if (bat.map.get("Percentage")) |p| {
                if (p.data == .integer) battery = @intCast(std.math.clamp(p.data.integer, 0, 100));
            }
        }
        try devices.append(arena, .{
            .mac = mac,
            .name = stringProp(props, "Alias") orelse name,
            .icon = stringProp(props, "Icon") orelse "",
            .paired = paired,
            .connected = connected,
            .battery = battery,
            .has_parts = hasUuid(props, earbuds.service_uuid),
        });
    }
    const props = adapter orelse return null;
    std.mem.sort(Device, devices.items, {}, deviceOrder);
    return .{
        .powered = boolProp(props, "Powered"),
        .discovering = boolProp(props, "Discovering"),
        .devices = devices.items,
    };
}

/// A running action: one `bluetoothctl` after another.
const Running = struct {
    action: Action,
    mac: [17]u8,
    step: usize = 0,
    child: std.process.Child = undefined,
};

pub const Watcher = struct {
    allocator: Allocator,
    io: std.Io,
    listener: Listener,

    /// `gdbus monitor`, which reports changes.
    monitor: ?std.process.Child = null,
    /// When to start it, while there is none.
    monitor_at: ?i64 = 0,
    /// Signals have arrived since `dirty_since`: read BlueZ again at `refresh_at`.
    refresh_at: ?i64 = null,
    dirty_since: ?i64 = null,

    running: ?Running = null,
    failure: ?[]const u8 = null,

    /// The parts of earbuds BlueZ knows one figure for.
    earbuds: earbuds.Asker = .{},

    pub fn init(allocator: Allocator, io: std.Io, listener: Listener) Watcher {
        return .{ .allocator = allocator, .io = io, .listener = listener };
    }

    pub fn deinit(self: *Watcher) void {
        if (self.monitor) |*child| child.kill(self.io);
        if (self.running) |*running| running.child.kill(self.io);
        self.earbuds.deinit();
    }

    /// Someone has started or stopped looking.
    pub fn watch(self: *Watcher, watched: bool) void {
        if (watched) self.earbuds.look();
    }

    pub fn pollfds(self: *const Watcher) [3]std.posix.pollfd {
        const monitor = if (self.monitor) |child| child.stdout.?.handle else -1;
        const action = if (self.running) |running| running.child.stdout.?.handle else -1;
        return .{ wake.readable(monitor), wake.readable(action), self.earbuds.pollfd() };
    }

    pub fn deadline(self: *const Watcher) ?i64 {
        return wake.earliest(&.{ self.monitor_at, self.refresh_at, self.earbuds.deadline() });
    }

    pub fn step(self: *Watcher, fds: []const std.posix.pollfd, now: i64) void {
        if (fds[0].revents != 0) self.readSignals(now);
        if (fds[1].revents != 0) self.readAction();
        if (self.monitor_at) |at| {
            if (now >= at) self.listen();
        }
        if (self.refresh_at) |at| {
            if (now >= at) self.refresh();
        }
        if (self.earbuds.step(fds[2].revents, now)) self.refresh();
    }

    fn listen(self: *Watcher) void {
        self.monitor_at = null;
        // Left at null if there is no such program.
        self.monitor = std.process.spawn(self.io, .{
            .argv = &.{ "gdbus", "monitor", "--system", "--dest", "org.bluez" },
            .stdin = .ignore,
            .stdout = .pipe,
            .stderr = .ignore,
        }) catch null;
        self.refresh();
    }

    /// Refresh once the burst is over.
    fn readSignals(self: *Watcher, now: i64) void {
        const child = &(self.monitor orelse return);
        var buf: [4096]u8 = undefined;
        if (c.read(child.stdout.?.handle, &buf, buf.len) <= 0) {
            child.kill(self.io);
            self.monitor = null;
            self.monitor_at = now + retry_ms;
            self.refresh();
            return;
        }
        if (self.dirty_since == null) self.dirty_since = now;
        self.refresh_at = @min(now + quiet_ms, self.dirty_since.? + max_wait_ms);
    }

    /// Run one device action at a time; requests made meanwhile are ignored.
    pub fn act(self: *Watcher, action: Action, mac: [17]u8) void {
        if (self.running != null) return;
        self.running = .{ .action = action, .mac = mac };
        self.failure = null;
        self.runStep();
        // Show "Working…".
        self.refresh();
    }

    /// Not bluetoothctl's own --timeout, which makes it wait that long even after it has
    /// succeeded. Without any limit, some failures never exit.
    fn runStep(self: *Watcher) void {
        const running = &self.running.?;
        const m: []const u8 = &running.mac;
        const steps: []const []const []const u8 = switch (running.action) {
            .connect => &.{&.{ "timeout", "15", "bluetoothctl", "connect", m }},
            .disconnect => &.{&.{ "timeout", "10", "bluetoothctl", "disconnect", m }},
            .remove => &.{&.{ "timeout", "10", "bluetoothctl", "remove", m }},
            // Trust lets the device reconnect by itself later.
            .pair => &.{
                &.{ "timeout", "30", "bluetoothctl", "--agent", "NoInputNoOutput", "pair", m },
                &.{ "timeout", "10", "bluetoothctl", "trust", m },
                &.{ "timeout", "15", "bluetoothctl", "connect", m },
            },
        };
        if (running.step == steps.len) return self.finish(true);
        running.child = std.process.spawn(self.io, .{
            .argv = steps[running.step],
            .stdin = .ignore,
            .stdout = .pipe,
            .stderr = .ignore,
        }) catch return self.finish(false);
    }

    /// Its output is of no interest, but it ending says the step is over.
    fn readAction(self: *Watcher) void {
        const running = &(self.running orelse return);
        var buf: [4096]u8 = undefined;
        if (c.read(running.child.stdout.?.handle, &buf, buf.len) > 0) return;
        const term = running.child.wait(self.io) catch return self.finish(false);
        if (term != .exited or term.exited != 0) return self.finish(false);
        running.step += 1;
        self.runStep();
    }

    fn finish(self: *Watcher, ok: bool) void {
        const action = self.running.?.action;
        self.running = null;
        self.failure = if (ok) null else switch (action) {
            .connect => "Could not connect. Is the device on and in range?",
            .disconnect => "Could not disconnect.",
            .pair => "Pairing failed. Put the device in pairing mode and retry.",
            .remove => "Could not forget the device.",
        };
        self.refresh();
    }

    fn refresh(self: *Watcher) void {
        self.refresh_at = null;
        self.dirty_since = null;
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const a = arena.allocator();

        const json = spawn.runCapture(a, self.io, &.{
            "busctl",                             "--system",          "--json=short", "--timeout=3", "call", "org.bluez", "/",
            "org.freedesktop.DBus.ObjectManager", "GetManagedObjects",
        }, 2 * 1024 * 1024) catch {
            self.listener.send(.{ .bluetooth = null });
            return;
        };
        var state = (parseObjects(a, json) catch null) orelse {
            self.listener.send(.{ .bluetooth = null });
            return;
        };
        if (self.running) |*running| state.busy = &running.mac;
        state.failure = self.failure;
        if (a.dupe(Device, state.devices)) |list| {
            self.earbuds.attach(list);
            state.devices = list;
        } else |_| {}
        self.listener.send(.{ .bluetooth = state });
    }
};

test "isAddress accepts only MAC addresses" {
    try std.testing.expect(isAddress("2C:BE:EB:E5:4D:59"));
    try std.testing.expect(!isAddress("2C:BE:EB:E5:4D:5"));
    try std.testing.expect(!isAddress("--agent=xxxxxxxxx"));
}

test "parseObjects lists named or paired devices, connected first, with battery" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const json =
        \\{"type":"a{oa{sa{sv}}}","data":[{
        \\"/org/bluez/hci0":{"org.bluez.Adapter1":{"Powered":{"type":"b","data":true}}},
        \\"/a":{"org.bluez.Device1":{"Address":{"type":"s","data":"AA:AA:AA:AA:AA:AA"},"Name":{"type":"s","data":"Mouse"},"Paired":{"type":"b","data":true}}},
        \\"/b":{"org.bluez.Device1":{"Address":{"type":"s","data":"BB:BB:BB:BB:BB:BB"},"Name":{"type":"s","data":"Buds"},"Connected":{"type":"b","data":true}},
        \\      "org.bluez.Battery1":{"Percentage":{"type":"y","data":70}}},
        \\"/c":{"org.bluez.Device1":{"Address":{"type":"s","data":"CC:CC:CC:CC:CC:CC"}}}
        \\}]}
    ;
    const bt = (try parseObjects(arena.allocator(), json)).?;
    try std.testing.expect(bt.powered and !bt.discovering);
    try std.testing.expectEqual(@as(usize, 2), bt.devices.len);
    try std.testing.expectEqualStrings("Buds", bt.devices[0].name);
    try std.testing.expectEqual(@as(?u8, 70), bt.devices[0].battery);
    try std.testing.expectEqual(@as(?u8, null), bt.devices[1].battery);
}
