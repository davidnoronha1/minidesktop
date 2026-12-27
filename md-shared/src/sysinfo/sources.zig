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
const gpu = @import("vendor/asus_gpu.zig");
const keyboard = @import("keyboard.zig");
const power = @import("power.zig");
const usage = @import("usage.zig");
const tailscale = @import("tailscale.zig");

pub const Sources = struct {
    allocator: Allocator,
    main: *aerogel.Tasks,
    worker: *aerogel.Tasks,

    audio: ?audio.Watcher,
    bluetooth: ?bluetooth.Watcher,
    devices: ?devices.Watcher,
    power: power.Reader,
    gpu: gpu.Reader,
    tailscale: ?tailscale.Watcher,
    usage: ?usage.Monitor,

    pub fn start(allocator: Allocator, io: std.Io, main: *aerogel.Tasks, listener: sysinfo.Listener, icons: ?*const aerogel.utils.icons.Icons, enabled: sysinfo.Topics) !*Sources {
        const worker = try main.worker();
        const self = try allocator.create(Sources);
        self.* = .{
            .allocator = allocator,
            .main = main,
            .worker = worker,
            .audio = if (enabled.contains(.audio)) .init(allocator, io, listener, icons) else null,
            .bluetooth = if (enabled.contains(.bluetooth)) .init(allocator, io, listener) else null,
            .devices = if (enabled.contains(.keyboard) or enabled.contains(.backlight) or enabled.contains(.power)) .init(allocator, io, listener, &self.power) else null,
            .power = .{ .allocator = allocator, .io = io, .listener = listener, .loop = worker },
            .gpu = .{ .allocator = allocator, .io = io, .listener = listener, .loop = worker },
            .tailscale = if (enabled.contains(.tailscale)) .{ .allocator = allocator, .io = io, .listener = listener } else null,
            .usage = if (enabled.contains(.usage) or enabled.contains(.activity) or enabled.contains(.processor)) .init(allocator, io, listener) else null,
        };
        errdefer self.stop();
        if (self.bluetooth) |*source| try main.add(.init(source));
        if (self.devices) |*source| try main.add(.init(source));
        if (self.audio) |*source| try worker.add(.init(source));
        if (self.tailscale) |*source| try worker.add(.init(source));
        if (self.usage) |*source| try worker.add(.init(source));
        if (enabled.contains(.gpu)) self.gpu.request();
        return self;
    }

    /// Returns once nothing of it is running any more.
    pub fn stop(self: *Sources) void {
        self.main.remove(self);
        self.worker.remove(self);
        if (self.usage) |*source| {
            self.worker.remove(source);
            source.deinit();
        }
        if (self.tailscale) |*source| {
            self.worker.remove(source);
            source.deinit();
        }
        if (self.devices) |*source| {
            self.main.remove(source);
            source.deinit();
        }
        if (self.bluetooth) |*source| {
            self.main.remove(source);
            source.deinit();
        }
        if (self.audio) |*source| {
            self.worker.remove(source);
            source.deinit();
        }
        self.worker.remove(&self.power);
        self.worker.remove(&self.gpu);
        self.allocator.destroy(self);
    }

    pub fn watch(self: *Sources, topics: sysinfo.Topics) !void {
        try self.main.postWith(self, watchOnMain, topics);
        try self.worker.postWith(self, watchOnWorker, topics);
    }

    fn watchOnMain(self: *Sources, topics: sysinfo.Topics) void {
        if (self.devices) |*source| source.watch(.{ .power = topics.contains(.power), .keyboard = topics.contains(.keyboard) }, self.main.now());
        if (self.bluetooth) |*source| source.watch(topics.contains(.bluetooth));
    }

    fn watchOnWorker(self: *Sources, topics: sysinfo.Topics) void {
        if (topics.contains(.gpu)) self.gpu.request();
        if (self.tailscale) |*source| source.watch(topics.contains(.tailscale));
        if (self.usage) |*source| source.processor.watch(topics.contains(.processor));
        if (self.usage) |*source| source.watch(topics.contains(.activity), self.worker.now());
    }

    pub fn setGpuMode(self: *Sources, mode: gpu.Mode) void {
        self.gpu.setMode(mode);
    }

    pub const Effect = struct { effect: keyboard.Effect, color: u24 };

    pub fn setEffect(self: *Sources, effect: Effect) !void {
        try self.main.postWith(self, applyEffect, effect);
    }

    fn applyEffect(self: *Sources, asked: Effect) void {
        if (self.devices) |*source| source.setEffect(asked.effect, asked.color);
    }

    pub fn askBluetooth(self: *Sources, request: bluetooth.Request) !void {
        try self.main.postWith(self, applyBluetooth, request);
    }

    fn applyBluetooth(self: *Sources, request: bluetooth.Request) void {
        if (self.bluetooth) |*source| source.act(request);
    }
};
