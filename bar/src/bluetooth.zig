//! Bluetooth through BlueZ: the device list comes from `busctl`, changes are noticed with
//! `gdbus monitor`, and actions run `bluetoothctl`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c = std.c;
const state_mod = @import("state.zig");
const spawn_mod = @import("spawn.zig");
const earbuds = @import("earbuds.zig");

/// Earbuds don't announce changes to their parts, so ask this often while connected.
const earbuds_every_ms = 30_000;
const max_earbuds = 4;
const Earbuds = struct { mac: [17]u8, parts: ?earbuds.Parts = null };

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

fn deviceOrder(_: void, a: state_mod.BluetoothDevice, b: state_mod.BluetoothDevice) bool {
    if (a.connected != b.connected) return a.connected;
    if (a.paired != b.paired) return a.paired;
    return std.ascii.lessThanIgnoreCase(a.name, b.name);
}

/// Parse `busctl --json=short call org.bluez / ... GetManagedObjects`.
/// Null when there is no adapter. Everything returned lives in `arena`.
pub fn parseObjects(arena: Allocator, json: []const u8) !?state_mod.Bluetooth {
    const reply = try std.json.parseFromSliceLeaky(Reply, arena, json, .{ .ignore_unknown_fields = true });
    if (reply.data.len == 0) return null;

    var adapter: ?Properties = null;
    var devices: std.ArrayList(state_mod.BluetoothDevice) = .empty;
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
    std.mem.sort(state_mod.BluetoothDevice, devices.items, {}, deviceOrder);
    return .{
        .powered = boolProp(props, "Powered"),
        .discovering = boolProp(props, "Discovering"),
        .devices = devices.items,
    };
}

pub const Watcher = struct {
    allocator: Allocator,
    io: std.Io,
    store: *state_mod.Store,
    stopping: std.atomic.Value(bool) = .init(false),
    child_pid: std.atomic.Value(c.pid_t) = .init(-1),
    thread: ?std.Thread = null,

    /// Orders publishing: held while BlueZ is read, so never taken by the HTTP server.
    mutex: std.Io.Mutex = .init,
    /// Guards `busy` and `failure`, and is only ever held briefly.
    action_mutex: std.Io.Mutex = .init,
    busy: ?[17]u8 = null,
    failure: ?[]const u8 = null,
    actions_running: std.atomic.Value(u32) = .init(0),

    /// Connected earbuds and their last answer. Guarded by `mutex`.
    buds: [max_earbuds]Earbuds = undefined,
    buds_len: usize = 0,
    buds_thread: ?std.Thread = null,
    /// Written when earbuds connect, and to stop the thread.
    buds_wake: [2]c_int = .{ -1, -1 },

    pub fn start(allocator: Allocator, io: std.Io, store: *state_mod.Store) !*Watcher {
        const self = try allocator.create(Watcher);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .io = io, .store = store };
        if (c.pipe(&self.buds_wake) != 0) return error.PipeFailed;
        self.buds_thread = try std.Thread.spawn(.{}, budsLoop, .{self});
        self.thread = try std.Thread.spawn(.{}, runLoop, .{self});
        return self;
    }

    pub fn stop(self: *Watcher) void {
        self.stopping.store(true, .release);
        const pid = self.child_pid.load(.acquire);
        if (pid > 0) _ = c.kill(pid, .TERM);
        if (self.thread) |t| t.join();
        // Bounded by the `timeout` around bluetoothctl.
        while (self.actions_running.load(.acquire) != 0) {
            std.Io.sleep(self.io, .{ .nanoseconds = 50 * std.time.ns_per_ms }, .awake) catch break;
        }
        _ = c.write(self.buds_wake[1], "x", 1);
        if (self.buds_thread) |t| t.join();
        for (self.buds_wake) |fd| _ = c.close(fd);
        self.allocator.destroy(self);
    }

    pub fn setPower(self: *Watcher, on: bool) void {
        spawn_mod.spawnDetached(self.allocator, &.{ "bluetoothctl", "power", if (on) "on" else "off" }) catch {};
    }

    /// Discovery lasts as long as the bluetoothctl that asked for it.
    pub fn scan(self: *Watcher) void {
        spawn_mod.spawnDetached(self.allocator, &.{ "bluetoothctl", "--timeout", "20", "scan", "on" }) catch {};
    }

    /// Run one device action at a time on its own thread; requests made meanwhile are ignored.
    /// Returns at once.
    pub fn act(self: *Watcher, action: Action, mac: []const u8) !void {
        if (!isAddress(mac)) return error.InvalidAddress;
        {
            self.action_mutex.lockUncancelable(self.io);
            defer self.action_mutex.unlock(self.io);
            if (self.busy != null) return;
            self.busy = mac[0..17].*;
            self.failure = null;
        }
        _ = self.actions_running.fetchAdd(1, .acq_rel);
        const thread = std.Thread.spawn(.{}, runAction, .{ self, action, mac[0..17].* }) catch |err| {
            _ = self.actions_running.fetchSub(1, .acq_rel);
            self.action_mutex.lockUncancelable(self.io);
            defer self.action_mutex.unlock(self.io);
            self.busy = null;
            return err;
        };
        thread.detach();
    }

    /// Not bluetoothctl's own --timeout, which makes it wait that long even after it has
    /// succeeded. Without any limit, some failures never exit.
    fn bluetoothctl(self: *Watcher, argv: []const []const u8) bool {
        const out = spawn_mod.runCapture(self.allocator, self.io, argv, 64 * 1024) catch return false;
        self.allocator.free(out);
        return true;
    }

    fn runAction(self: *Watcher, action: Action, mac: [17]u8) void {
        defer _ = self.actions_running.fetchSub(1, .acq_rel);
        // Show "Working…".
        self.refresh();
        const m: []const u8 = &mac;
        const ok = switch (action) {
            .connect => self.bluetoothctl(&.{ "timeout", "15", "bluetoothctl", "connect", m }),
            .disconnect => self.bluetoothctl(&.{ "timeout", "10", "bluetoothctl", "disconnect", m }),
            .remove => self.bluetoothctl(&.{ "timeout", "10", "bluetoothctl", "remove", m }),
            // Trust lets the device reconnect by itself later.
            .pair => self.bluetoothctl(&.{ "timeout", "30", "bluetoothctl", "--agent", "NoInputNoOutput", "pair", m }) and
                self.bluetoothctl(&.{ "timeout", "10", "bluetoothctl", "trust", m }) and
                self.bluetoothctl(&.{ "timeout", "15", "bluetoothctl", "connect", m }),
        };
        {
            self.action_mutex.lockUncancelable(self.io);
            defer self.action_mutex.unlock(self.io);
            self.busy = null;
            self.failure = if (ok) null else switch (action) {
                .connect => "Could not connect. Is the device on and in range?",
                .disconnect => "Could not disconnect.",
                .pair => "Pairing failed. Put the device in pairing mode and retry.",
                .remove => "Could not forget the device.",
            };
        }
        self.refresh();
    }

    fn refresh(self: *Watcher) void {
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const a = arena.allocator();

        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        const json = spawn_mod.runCapture(a, self.io, &.{
            "busctl",                             "--system",          "--json=short", "call", "org.bluez", "/",
            "org.freedesktop.DBus.ObjectManager", "GetManagedObjects",
        }, 2 * 1024 * 1024) catch {
            self.store.setBluetooth(null) catch {};
            return;
        };
        var state = (parseObjects(a, json) catch null) orelse {
            self.store.setBluetooth(null) catch {};
            return;
        };
        var busy: [17]u8 = undefined;
        {
            self.action_mutex.lockUncancelable(self.io);
            defer self.action_mutex.unlock(self.io);
            if (self.busy) |mac| {
                busy = mac;
                state.busy = &busy;
            }
            state.failure = self.failure;
        }
        self.addParts(a, &state) catch {};
        self.store.setBluetooth(state) catch {};
    }

    /// Keep `buds` in step with what is connected, and attach the last answers. `mutex` held.
    fn addParts(self: *Watcher, arena: Allocator, state: *state_mod.Bluetooth) !void {
        const devices = try arena.dupe(state_mod.BluetoothDevice, state.devices);
        var next: [max_earbuds]Earbuds = undefined;
        var len: usize = 0;
        var added = false;
        for (devices) |*device| {
            if (!device.connected or !device.has_parts or !isAddress(device.mac) or len == next.len) continue;
            next[len] = .{ .mac = device.mac[0..17].* };
            for (self.buds[0..self.buds_len]) |old| {
                if (std.mem.eql(u8, &old.mac, &next[len].mac)) {
                    next[len].parts = old.parts;
                    break;
                }
            } else added = true;
            device.parts = next[len].parts;
            len += 1;
        }
        @memcpy(self.buds[0..len], next[0..len]);
        self.buds_len = len;
        state.devices = devices;
        if (added) _ = c.write(self.buds_wake[1], "n", 1);
    }

    fn budsLoop(self: *Watcher) void {
        var fds = [1]std.posix.pollfd{.{ .fd = self.buds_wake[0], .events = std.posix.POLL.IN, .revents = 0 }};
        while (true) {
            self.mutex.lockUncancelable(self.io);
            const buds = self.buds;
            const len = self.buds_len;
            self.mutex.unlock(self.io);

            var changed = false;
            for (buds[0..len]) |bud| {
                // A failed query keeps the last answer: the channel may be busy.
                const parts = earbuds.query(&bud.mac) orelse continue;
                self.mutex.lockUncancelable(self.io);
                defer self.mutex.unlock(self.io);
                for (self.buds[0..self.buds_len]) |*current| {
                    if (!std.mem.eql(u8, &current.mac, &bud.mac)) continue;
                    if (current.parts == null or !std.meta.eql(current.parts.?, parts)) changed = true;
                    current.parts = parts;
                }
            }
            if (changed) self.refresh();

            if (c.poll(&fds, fds.len, if (len > 0) earbuds_every_ms else -1) > 0) {
                var buf: [16]u8 = undefined;
                const n = c.read(self.buds_wake[0], &buf, buf.len);
                if (n <= 0 or self.stopping.load(.acquire)) return;
                // A device that has just connected may not accept the channel at once.
                std.Io.sleep(self.io, .{ .nanoseconds = 2 * std.time.ns_per_s }, .awake) catch {};
            }
            if (self.stopping.load(.acquire)) return;
        }
    }

    fn runLoop(self: *Watcher) void {
        self.refresh();

        var child = std.process.spawn(self.io, .{
            .argv = &.{ "gdbus", "monitor", "--system", "--dest", "org.bluez" },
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
        var waited: u32 = 0;
        var dirty = false;
        while (!self.stopping.load(.acquire)) {
            const ready = c.poll(&fds, fds.len, if (dirty) quiet_ms else -1);
            if (ready < 0) continue;
            if (ready > 0) {
                if (c.read(stdout.handle, &buf, buf.len) <= 0) break;
                dirty = true;
                // Each read counts as one slice of the wait, so a steady stream can't starve us.
                waited += 50;
                if (waited < max_wait_ms) continue;
            }
            self.refresh();
            dirty = false;
            waited = 0;
        }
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
