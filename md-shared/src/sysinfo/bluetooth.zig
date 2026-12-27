//! Bluetooth through BlueZ, over the system D-Bus. Nothing here waits for BlueZ: replies arrive
//! as messages, and are recognised by the serial number of the call.

const std = @import("std");
const Allocator = std.mem.Allocator;
const dbus = @import("dbus");
const c = dbus.c;
const Listener = @import("sysinfo.zig").Listener;
const earbuds = @import("vendor/nothing_earbuds.zig");
const os = @import("os.zig");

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
    devices: []Device,
    /// Address of the device an action is running for.
    busy: ?[]const u8 = null,
    /// Why the last action failed.
    failure: ?[]const u8 = null,
};

const adapter_interface = "org.bluez.Adapter1";
const device_interface = "org.bluez.Device1";
const agent_manager_interface = "org.bluez.AgentManager1";
const agent_path = "/org/minidesktop/agent";

/// Before connecting to the bus again, should it have gone or not be there yet.
const retry_ms = 5_000;

/// BlueZ sends a burst of signals for one change; refresh once it has been quiet this long.
const quiet_ms = 250;
/// ...but never wait longer than this while signals keep coming (RSSI during a scan).
const max_wait_ms = 1500;
const scan_ms = 20_000;
/// Give up on an action when one step of it takes this long; some failures get no reply.
const step_ms = 15_000;
const pair_ms = 30_000;

pub const Action = enum { connect, disconnect, pair, remove };

pub const Request = union(enum) {
    power: bool,
    /// Look for new devices for a while.
    scan,
    /// `mac` has passed `isAddress`.
    device: struct { action: Action, mac: [17]u8 },
};

/// Accept only `XX:XX:XX:XX:XX:XX`. It becomes part of an object path, and libdbus ends the whole
/// program when given one that isn't valid.
pub fn isAddress(text: []const u8) bool {
    if (text.len != 17) return false;
    for (text, 0..) |ch, i| {
        const ok = if (i % 3 == 2) ch == ':' else std.ascii.isHex(ch);
        if (!ok) return false;
    }
    return true;
}

fn deviceOrder(_: void, a: Device, b: Device) bool {
    if (a.connected != b.connected) return a.connected;
    if (a.paired != b.paired) return a.paired;
    return std.ascii.lessThanIgnoreCase(a.name, b.name);
}

const Objects = struct {
    /// Path of the adapter in use.
    adapter: [:0]const u8,
    state: State,
};

/// The properties that are of interest, of any interface.
const Property = enum { Address, Alias, Connected, Discovering, Icon, Name, Paired, Percentage, Powered, UUIDs };

/// Read the reply to GetManagedObjects, which is `a{oa{sa{sv}}}`: properties by interface by
/// object. Null when there is no adapter. The list is in `arena`, its strings in the message.
fn readObjects(arena: Allocator, reply: dbus.Message) !?Objects {
    var adapter: ?Objects = null;
    var devices: std.ArrayList(Device) = .empty;
    var args: dbus.Iter = .init(reply);
    var objects = args.enter(c.DBUS_TYPE_ARRAY) orelse return null;
    while (objects.entry()) |object| {
        const path, var object_value = object;
        var interfaces = object_value.enter(c.DBUS_TYPE_ARRAY) orelse continue;
        var device: ?Device = null;
        var battery: ?u8 = null;
        while (interfaces.entry()) |interface| {
            const name, var interface_value = interface;
            var properties = interface_value.enter(c.DBUS_TYPE_ARRAY) orelse continue;
            if (std.mem.eql(u8, name, device_interface)) {
                device = readDevice(&properties);
            } else if (std.mem.eql(u8, name, adapter_interface)) {
                if (adapter == null) adapter = .{ .adapter = path, .state = readAdapter(&properties) };
            } else if (std.mem.eql(u8, name, "org.bluez.Battery1")) {
                while (properties.property()) |property| {
                    const key, var value = property;
                    if (std.mem.eql(u8, key, "Percentage")) battery = value.byte();
                }
            }
        }
        if (device) |*d| {
            if (battery) |percent| d.battery = @min(percent, 100);
            try devices.append(arena, d.*);
        }
    }
    if (adapter) |*found| {
        std.mem.sort(Device, devices.items, {}, deviceOrder);
        found.state.devices = devices.items;
    }
    return adapter;
}

fn readAdapter(properties: *dbus.Iter) State {
    var state: State = .{ .powered = false, .discovering = false, .devices = &.{} };
    while (properties.property()) |property| {
        const key, var value = property;
        switch (std.meta.stringToEnum(Property, key) orelse continue) {
            .Powered => state.powered = value.boolean() orelse continue,
            .Discovering => state.discovering = value.boolean() orelse continue,
            else => {},
        }
    }
    return state;
}

fn readDevice(properties: *dbus.Iter) ?Device {
    var device: Device = .{ .mac = "", .name = "" };
    var named = false;
    while (properties.property()) |property| {
        const key, var value = property;
        switch (std.meta.stringToEnum(Property, key) orelse continue) {
            .Address => device.mac = value.string() orelse continue,
            // What the user calls it, or else its name, or else its address.
            .Alias => device.name = value.string() orelse continue,
            .Name => named = true,
            .Icon => device.icon = value.string() orelse continue,
            .Paired => device.paired = value.boolean() orelse continue,
            .Connected => device.connected = value.boolean() orelse continue,
            .UUIDs => {
                var uuids = value.enter(c.DBUS_TYPE_ARRAY) orelse continue;
                while (uuids.string()) |uuid| : (uuids.next()) {
                    if (std.ascii.eqlIgnoreCase(uuid, earbuds.service_uuid)) device.has_parts = true;
                }
            },
            else => {},
        }
    }
    // A scan turns up many nameless beacons; they can't be told apart, so leave them out.
    return if (device.mac.len > 0 and (named or device.paired)) device else null;
}

/// An action on a device: one call after another, each once the last has succeeded.
const Running = struct {
    action: Action,
    mac: [17]u8,
    step: usize = 0,
    /// Of the current step's call.
    serial: u32 = 0,
    give_up_at: i64 = 0,

    const Step = enum { register_agent, pair, trust, connect, disconnect, remove };

    fn steps(self: Running) []const Step {
        return switch (self.action) {
            .connect => &.{.connect},
            .disconnect => &.{.disconnect},
            .remove => &.{.remove},
            // Trust lets the device reconnect by itself later.
            .pair => &.{ .register_agent, .pair, .trust, .connect },
        };
    }
};

pub const Watcher = struct {
    allocator: Allocator,
    io: std.Io,
    listener: Listener,

    conn: ?dbus.Connection = null,
    /// When to connect, while there is no connection.
    connect_at: ?i64 = 0,
    /// Serial of the call that reads BlueZ's objects, until its reply is here.
    reading: u32 = 0,
    /// Signals have arrived since `dirty_since`: read BlueZ again at `refresh_at`.
    refresh_at: ?i64 = null,
    dirty_since: ?i64 = null,

    /// Path of the adapter in use, as last read; empty if there is none.
    adapter: [:0]const u8 = "",
    power_serial: u32 = 0,
    power_unblock_tried: bool = false,
    scan_until: ?i64 = null,
    running: ?Running = null,
    failure: ?[]const u8 = null,

    /// The parts of earbuds BlueZ knows one figure for.
    earbuds: earbuds.Asker = .{},

    pub fn init(allocator: Allocator, io: std.Io, listener: Listener) Watcher {
        return .{ .allocator = allocator, .io = io, .listener = listener };
    }

    pub fn deinit(self: *Watcher) void {
        self.disconnect();
        self.remember("") catch unreachable;
        self.earbuds.deinit();
    }

    /// Someone has started or stopped looking.
    pub fn watch(self: *Watcher, watched: bool) void {
        if (watched) self.earbuds.look();
    }

    pub fn pollfds(self: *const Watcher) [2]std.posix.pollfd {
        var bus = os.readable(-1);
        if (self.conn) |conn| {
            _ = c.dbus_connection_get_unix_fd(conn, &bus.fd);
            if (c.dbus_connection_has_messages_to_send(conn) != 0) bus.events |= std.posix.POLL.OUT;
        }
        return .{ bus, self.earbuds.pollfd() };
    }

    pub fn deadline(self: *const Watcher) ?i64 {
        if (self.conn) |conn| {
            // Sending can receive as well, and the socket doesn't report those messages again.
            if (c.dbus_connection_get_dispatch_status(conn) == c.DBUS_DISPATCH_DATA_REMAINS) return 0;
        }
        const give_up_at = if (self.running) |running| running.give_up_at else null;
        return os.earliest(&.{ self.connect_at, self.refresh_at, self.scan_until, give_up_at, self.earbuds.deadline() });
    }

    pub fn step(self: *Watcher, fds: []const std.posix.pollfd, now: i64) void {
        if (self.conn) |conn| {
            _ = c.dbus_connection_read_write(conn, 0);
            while (c.dbus_connection_pop_message(conn)) |msg| {
                defer c.dbus_message_unref(msg);
                self.receive(conn, msg, now);
            }
            if (c.dbus_connection_get_is_connected(conn) == 0) {
                self.disconnect();
                self.connect_at = now + retry_ms;
                self.listener.send(.{ .bluetooth = null });
            }
        }
        if (due(self.connect_at, now)) self.connect(now);
        if (due(self.scan_until, now)) {
            self.scan_until = null;
            _ = self.call(self.adapter, adapter_interface, "StopDiscovery", .{});
        }
        if (self.running) |running| {
            if (now >= running.give_up_at) self.finish(false);
        }
        if (due(self.refresh_at, now)) self.refresh();
        if (self.earbuds.step(fds[1].revents, now)) self.refresh();
    }

    fn due(at: ?i64, now: i64) bool {
        return if (at) |t| now >= t else false;
    }

    fn connect(self: *Watcher, now: i64) void {
        const conn = c.dbus_bus_get_private(c.DBUS_BUS_SYSTEM, null) orelse {
            self.connect_at = now + retry_ms;
            self.listener.send(.{ .bluetooth = null });
            return;
        };
        self.connect_at = null;
        self.conn = conn;
        c.dbus_connection_set_exit_on_disconnect(conn, 0);
        // The second tells when BlueZ starts or stops.
        for ([_][*:0]const u8{
            "type='signal',sender='org.bluez'",
            "type='signal',sender='org.freedesktop.DBus',member='NameOwnerChanged',arg0='org.bluez'",
        }) |rule| c.dbus_bus_add_match(conn, rule, null);
        self.refresh();
    }

    fn disconnect(self: *Watcher) void {
        const conn = self.conn orelse return;
        c.dbus_connection_close(conn);
        c.dbus_connection_unref(conn);
        self.conn = null;
        self.reading = 0;
        self.power_serial = 0;
        self.power_unblock_tried = false;
        self.refresh_at = null;
        self.dirty_since = null;
        self.scan_until = null;
        self.running = null;
    }

    /// Call BlueZ and return the call's serial number, 0 if that isn't possible.
    fn call(self: *Watcher, path: [:0]const u8, interface: [*:0]const u8, member: [*:0]const u8, args: anytype) u32 {
        const conn = self.conn orelse return 0;
        if (path.len == 0) return 0;
        return dbus.start(conn, .{ .dest = "org.bluez", .path = path }, interface, member, args);
    }

    fn receive(self: *Watcher, conn: dbus.Connection, msg: dbus.Message, now: i64) void {
        const kind = c.dbus_message_get_type(msg);
        switch (kind) {
            c.DBUS_MESSAGE_TYPE_METHOD_CALL => self.answerAgent(conn, msg),
            c.DBUS_MESSAGE_TYPE_METHOD_RETURN, c.DBUS_MESSAGE_TYPE_ERROR => {
                const ok = kind == c.DBUS_MESSAGE_TYPE_METHOD_RETURN;
                const serial = c.dbus_message_get_reply_serial(msg);
                if (serial == self.reading) {
                    self.reading = 0;
                    self.publish(if (ok) msg else null);
                } else if (self.power_serial != 0 and serial == self.power_serial) {
                    self.power_serial = 0;
                    if (ok) {
                        self.failure = null;
                        self.power_unblock_tried = false;
                    } else if (!self.power_unblock_tried and isBlockedError(msg)) {
                        self.power_unblock_tried = true;
                        if (self.unblockRfkill()) {
                            self.power_serial = self.call(self.adapter, c.DBUS_INTERFACE_PROPERTIES, "Set", .{
                                adapter_interface, "Powered", .{ .variant = true },
                            });
                        } else {
                            self.failure = "Bluetooth is blocked by rfkill.";
                            self.refresh();
                        }
                    } else {
                        self.failure = if (isBlockedError(msg))
                            "Bluetooth is blocked by rfkill."
                        else
                            "Could not turn Bluetooth on or off.";
                        self.refresh();
                    }
                } else if (self.running) |*running| {
                    if (serial != running.serial) return;
                    if (!ok) return self.finish(false);
                    running.step += 1;
                    self.runStep(now);
                }
            },
            c.DBUS_MESSAGE_TYPE_SIGNAL => {
                if (c.dbus_message_is_signal(msg, c.DBUS_INTERFACE_DBUS, "NameAcquired") != 0) return;
                // Refresh once the burst is over.
                if (self.dirty_since == null) self.dirty_since = now;
                self.refresh_at = @min(now + quiet_ms, self.dirty_since.? + max_wait_ms);
            },
            else => {},
        }
    }

    pub fn act(self: *Watcher, request: Request) void {
        const now = os.milliseconds(self.io);
        switch (request) {
            .power => |on| {
                self.failure = null;
                self.power_unblock_tried = false;
                self.power_serial = self.call(self.adapter, c.DBUS_INTERFACE_PROPERTIES, "Set", .{
                    adapter_interface, "Powered", .{ .variant = on },
                });
            },
            .scan => {
                _ = self.call(self.adapter, adapter_interface, "StartDiscovery", .{});
                self.scan_until = now + scan_ms;
            },
            .device => |device| {
                // One at a time: those asked for meanwhile are ignored.
                if (self.running != null) return;
                self.running = .{ .action = device.action, .mac = device.mac };
                self.failure = null;
                self.runStep(now);
                // Show "Working…".
                self.refresh();
            },
        }
    }

    fn runStep(self: *Watcher, now: i64) void {
        const running = &self.running.?;
        const steps = running.steps();
        if (running.step == steps.len) return self.finish(true);
        var buf: [256]u8 = undefined;
        const device = devicePath(&buf, self.adapter, running.mac) catch return self.finish(false);
        const next = steps[running.step];
        running.serial = switch (next) {
            .register_agent => self.call("/org/bluez", agent_manager_interface, "RegisterAgent", .{
                .{ .path = agent_path }, "NoInputNoOutput",
            }),
            .pair => self.call(device, device_interface, "Pair", .{}),
            .trust => self.call(device, c.DBUS_INTERFACE_PROPERTIES, "Set", .{
                device_interface, "Trusted", .{ .variant = true },
            }),
            .connect => self.call(device, device_interface, "Connect", .{}),
            .disconnect => self.call(device, device_interface, "Disconnect", .{}),
            .remove => self.call(self.adapter, adapter_interface, "RemoveDevice", .{.{ .path = device }}),
        };
        if (running.serial == 0) return self.finish(false);
        running.give_up_at = now + @as(i64, if (next == .pair) pair_ms else step_ms);
    }

    fn finish(self: *Watcher, ok: bool) void {
        const running = self.running.?;
        self.running = null;
        if (running.action == .pair) {
            var buf: [256]u8 = undefined;
            if (!ok and running.steps()[running.step] == .pair) {
                if (devicePath(&buf, self.adapter, running.mac)) |device| {
                    _ = self.call(device, device_interface, "CancelPairing", .{});
                } else |_| {}
            }
            _ = self.call("/org/bluez", agent_manager_interface, "UnregisterAgent", .{.{ .path = agent_path }});
        }
        self.failure = if (ok) null else switch (running.action) {
            .connect => "Could not connect. Is the device on and in range?",
            .disconnect => "Could not disconnect.",
            .pair => "Pairing failed. Put the device in pairing mode and retry.",
            .remove => "Could not forget the device.",
        };
        self.refresh();
    }

    /// BlueZ asks its agent for permission while pairing. Give it for the device being paired;
    /// there is nobody to compare numbers or type a passkey.
    fn answerAgent(self: *Watcher, conn: dbus.Connection, msg: dbus.Message) void {
        const member = std.mem.span(c.dbus_message_get_member(msg) orelse return);
        const allowed = switch (std.meta.stringToEnum(enum { RequestAuthorization, AuthorizeService, Cancel, Release }, member) orelse
            return self.reject(conn, msg)) {
            .Cancel, .Release => true,
            .RequestAuthorization, .AuthorizeService => if (self.running) |running| blk: {
                var buf: [256]u8 = undefined;
                const device = devicePath(&buf, self.adapter, running.mac) catch break :blk false;
                break :blk running.action == .pair and std.mem.eql(u8, device, dbus.stringArg(msg) orelse "");
            } else false,
        };
        if (!allowed) return self.reject(conn, msg);
        dbus.send(conn, c.dbus_message_new_method_return(msg) orelse return);
    }

    fn reject(_: *Watcher, conn: dbus.Connection, msg: dbus.Message) void {
        dbus.send(conn, c.dbus_message_new_error(msg, "org.bluez.Error.Rejected", "Not supported") orelse return);
    }

    fn isBlockedError(msg: dbus.Message) bool {
        const name = c.dbus_message_get_error_name(msg) orelse return false;
        return std.mem.eql(u8, std.mem.span(name), "org.bluez.Error.Blocked");
    }

    fn unblockRfkill(self: *Watcher) bool {
        const res = std.process.run(self.allocator, self.io, .{
            .argv = &.{ "rfkill", "unblock", "bluetooth" },
            .stdout_limit = .limited(256),
            .stderr_limit = .limited(256),
        }) catch return false;
        defer self.allocator.free(res.stdout);
        defer self.allocator.free(res.stderr);
        return res.term == .exited and res.term.exited == 0;
    }

    fn refresh(self: *Watcher) void {
        self.refresh_at = null;
        self.dirty_since = null;
        self.reading = self.call("/", "org.freedesktop.DBus.ObjectManager", "GetManagedObjects", .{});
    }

    /// Tell the listener what BlueZ replied; null if it isn't running.
    fn publish(self: *Watcher, reply: ?dbus.Message) void {
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        const objects: ?Objects = if (reply) |msg| readObjects(arena.allocator(), msg) catch null else null;
        self.remember(if (objects) |found| found.adapter else "") catch {};
        var state = if (objects) |found| found.state else return self.listener.send(.{ .bluetooth = null });
        if (self.running) |*running| state.busy = &running.mac;
        state.failure = self.failure;
        self.earbuds.attach(state.devices);
        self.listener.send(.{ .bluetooth = state });
    }

    fn remember(self: *Watcher, adapter: [:0]const u8) !void {
        if (std.mem.eql(u8, adapter, self.adapter)) return;
        const copy = if (adapter.len > 0) try self.allocator.dupeSentinel(u8, adapter, 0) else "";
        if (self.adapter.len > 0) self.allocator.free(self.adapter);
        self.adapter = copy;
    }
};

/// BlueZ names a device's object after its address.
pub fn devicePath(buf: []u8, adapter: []const u8, mac: [17]u8) ![:0]const u8 {
    if (adapter.len == 0) return error.NoAdapter;
    var name = mac;
    std.mem.replaceScalar(u8, &name, ':', '_');
    _ = std.ascii.upperString(&name, &name);
    return std.fmt.bufPrintSentinel(buf, "{s}/dev_{s}", .{ adapter, &name }, 0);
}
