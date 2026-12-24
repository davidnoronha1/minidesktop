//! Puts each source on one of the program's two loops. What never waits (lights, Bluetooth) is on
//! the main one; what can take a while (sound, whose server may not answer, batteries, Tailscale,
//! CPU, memory and process figures) on its worker, where it doesn't hold up the page.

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
const tailscale = @import("tailscale.zig");

pub const Sources = struct {
    allocator: Allocator,
    main: *aerogel.Tasks,
    worker: *aerogel.Tasks,

    audio: audio.Watcher,
    bluetooth: bluetooth.Watcher,
    devices: devices.Watcher,
    power: power.Reader,
    tailscale: tailscale.Watcher,
    usage: usage.Monitor,

    pub fn start(allocator: Allocator, io: std.Io, main: *aerogel.Tasks, listener: sysinfo.Listener, icons: ?*const aerogel.utils.icons.Icons) !*Sources {
        const worker = try main.worker();
        const self = try allocator.create(Sources);
        self.* = .{
            .allocator = allocator,
            .main = main,
            .worker = worker,
            .audio = .init(allocator, io, listener, icons),
            .bluetooth = .init(allocator, io, listener),
            .devices = .init(allocator, io, listener, &self.power),
            .power = .{ .allocator = allocator, .io = io, .listener = listener, .loop = worker },
            .tailscale = .{ .allocator = allocator, .io = io, .listener = listener },
            .usage = .init(allocator, io, listener),
        };
        errdefer self.stop();
        try main.add(.init(&self.bluetooth));
        try main.add(.init(&self.devices));
        try worker.add(.init(&self.audio));
        try worker.add(.init(&self.tailscale));
        try worker.add(.init(&self.usage));
        return self;
    }

    /// Returns once nothing of it is running any more.
    pub fn stop(self: *Sources) void {
        for ([_]*anyopaque{ self, &self.bluetooth, &self.devices }) |ctx| self.main.remove(ctx);
        for ([_]*anyopaque{ self, &self.audio, &self.power, &self.tailscale, &self.usage }) |ctx| self.worker.remove(ctx);
        self.usage.deinit();
        self.tailscale.deinit();
        self.devices.deinit();
        self.bluetooth.deinit();
        self.audio.deinit();
        self.allocator.destroy(self);
    }

    pub fn watch(self: *Sources, topics: sysinfo.Topics) !void {
        try self.main.postWith(self, watchOnMain, topics);
        try self.worker.postWith(self, watchOnWorker, topics);
    }

    fn watchOnMain(self: *Sources, topics: sysinfo.Topics) void {
        self.devices.watch(.{ .power = topics.contains(.power), .keyboard = topics.contains(.keyboard) }, self.main.now());
        self.bluetooth.watch(topics.contains(.bluetooth));
    }

    fn watchOnWorker(self: *Sources, topics: sysinfo.Topics) void {
        self.tailscale.watch(topics.contains(.tailscale));
        self.usage.processor.watch(topics.contains(.processor));
        self.usage.watch(topics.contains(.activity), self.worker.now());
    }

    pub const Effect = struct { effect: keyboard.Effect, color: u24 };

    pub fn setEffect(self: *Sources, effect: Effect) !void {
        try self.main.postWith(self, applyEffect, effect);
    }

    fn applyEffect(self: *Sources, asked: Effect) void {
        self.devices.setEffect(asked.effect, asked.color);
    }

    pub fn askBluetooth(self: *Sources, request: bluetooth.Request) !void {
        try self.main.postWith(self, applyBluetooth, request);
    }

    fn applyBluetooth(self: *Sources, request: bluetooth.Request) void {
        self.bluetooth.act(request);
    }
};
