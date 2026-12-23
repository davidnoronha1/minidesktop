//! The sources, scheduled on two loops. What should react at once (sound, lights, Bluetooth)
//! runs on the host's; what takes a while (batteries, CPU, memory and process figures) on a
//! background loop of its own, where it delays nothing else.

const std = @import("std");
const Allocator = std.mem.Allocator;
const aerogel = @import("aerogel");
const sysinfo = @import("sysinfo.zig");
const audio = @import("audio.zig");
const bluetooth = @import("bluetooth.zig");
const devices = @import("devices.zig");
const keyboard = @import("keyboard.zig");
const power = @import("power.zig");
const usage = @import("usage.zig");
const wake = @import("wake.zig");

/// What other threads have asked for, until a loop gets to it.
const Asked = struct {
    watch: ?sysinfo.Topics = null,
    activity: bool = false,
    effect: ?struct { effect: keyboard.Effect, color: u24 } = null,
    action: ?struct { action: bluetooth.Action, mac: [17]u8 } = null,
};

pub const Sources = struct {
    allocator: Allocator,
    io: std.Io,
    main: *aerogel.Tasks,
    background: aerogel.Tasks,
    /// Guards `asked`, and is only ever held briefly.
    mutex: std.Io.Mutex = .init,
    asked: Asked = .{},

    audio: audio.Watcher,
    bluetooth: bluetooth.Watcher,
    devices: devices.Watcher,
    power: power.Reader,
    usage: usage.Monitor,

    /// Only on `main`'s thread, or before it runs.
    pub fn start(allocator: Allocator, io: std.Io, main: *aerogel.Tasks, listener: sysinfo.Listener) !*Sources {
        const self = try allocator.create(Sources);
        errdefer allocator.destroy(self);
        var background: aerogel.Tasks = try .init(allocator, io);
        errdefer background.deinit();
        self.* = .{
            .allocator = allocator,
            .io = io,
            .main = main,
            .background = background,
            .audio = .init(allocator, io, listener),
            .bluetooth = .init(allocator, io, listener),
            .devices = .init(allocator, io, listener, &self.power),
            .power = .{ .allocator = allocator, .io = io, .listener = listener, .loop = &self.background },
            .usage = .init(allocator, io, listener),
        };
        errdefer self.deinitSources();
        try main.add(.init(&self.audio));
        try main.add(.init(&self.bluetooth));
        try main.add(.init(&self.devices));
        try self.background.add(.init(&self.usage));
        try self.background.start();
        return self;
    }

    /// Only on `main`'s thread, or while it isn't running.
    pub fn stop(self: *Sources) void {
        // Returns once the job in progress has finished.
        self.background.stop();
        self.deinitSources();
        self.background.deinit();
        self.allocator.destroy(self);
    }

    fn deinitSources(self: *Sources) void {
        for ([_]*anyopaque{ self, &self.audio, &self.bluetooth, &self.devices }) |ctx| self.main.remove(ctx);
        self.usage.deinit();
        self.devices.deinit();
        self.bluetooth.deinit();
        self.audio.deinit();
    }

    pub fn watch(self: *Sources, topics: sysinfo.Topics) void {
        {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            self.asked.watch = topics;
            self.asked.activity = topics.contains(.activity);
        }
        self.main.post(self, applyWatch) catch {};
        self.background.post(self, applyActivity) catch {};
    }

    pub fn setEffect(self: *Sources, effect: keyboard.Effect, color: u24) void {
        {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            self.asked.effect = .{ .effect = effect, .color = color };
        }
        self.main.post(self, applyEffect) catch {};
    }

    pub fn act(self: *Sources, action: bluetooth.Action, mac: []const u8) !void {
        if (!bluetooth.isAddress(mac)) return error.InvalidAddress;
        {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            // One action at a time: later ones are ignored.
            if (self.asked.action == null) self.asked.action = .{ .action = action, .mac = mac[0..17].* };
        }
        try self.main.post(self, applyAction);
    }

    /// Take one of the things asked for.
    fn take(self: *Sources, comptime field: std.meta.FieldEnum(Asked)) @FieldType(Asked, @tagName(field)) {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const value = @field(self.asked, @tagName(field));
        if (field != .activity) @field(self.asked, @tagName(field)) = null;
        return value;
    }

    fn applyWatch(self: *Sources) void {
        const topics = self.take(.watch) orelse return;
        self.devices.watch(.{ .power = topics.contains(.power), .keyboard = topics.contains(.keyboard) }, wake.milliseconds(self.io));
        self.bluetooth.watch(topics.contains(.bluetooth));
    }

    fn applyActivity(self: *Sources) void {
        self.usage.watch(self.take(.activity), wake.milliseconds(self.io));
    }

    fn applyEffect(self: *Sources) void {
        const asked = self.take(.effect) orelse return;
        self.devices.keyboard.setEffect(asked.effect, asked.color);
    }

    fn applyAction(self: *Sources) void {
        const asked = self.take(.action) orelse return;
        self.bluetooth.act(asked.action, asked.mac);
    }
};
