//! What the computer is doing: sound, screen and keyboard light, Bluetooth, batteries, CPU,
//! memory and VRAM. It knows nothing about who is asking: a program gives `System.start` a
//! listener, receives an `Event` whenever something changes, and changes things with `Command`s.
//!
//! Sources wait for the system to announce a change. The only figures read on a timer are the
//! ones Linux has no event for; each such place says why.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const audio = @import("audio.zig");
pub const backlight = @import("backlight.zig");
pub const bluetooth = @import("bluetooth.zig");
pub const devices = @import("devices.zig");
pub const keyboard = @import("keyboard.zig");
pub const power = @import("power.zig");
pub const spawn = @import("spawn.zig");
pub const usage = @import("usage.zig");

/// The latest value of one topic. Null: the computer has no such thing, or it can't be read.
pub const Event = union(enum) {
    audio: ?audio.State,
    backlight: ?backlight.State,
    bluetooth: ?bluetooth.State,
    keyboard: ?keyboard.State,
    power: []const power.Battery,
    /// CPU, memory and VRAM right now.
    usage: usage.Now,
    /// Their last two minutes, and the largest applications. Only sent while watched.
    activity: usage.Activity,
};

pub const Topic = std.meta.Tag(Event);
pub const Topics = std.EnumSet(Topic);

pub const Listener = struct {
    ctx: ?*anyopaque,
    /// Called from the sources' threads, one call at a time per topic. The event's memory is
    /// only valid during the call, and an event may repeat the value before it.
    on_event: *const fn (ctx: ?*anyopaque, event: Event) void,

    pub fn send(self: Listener, event: Event) void {
        self.on_event(self.ctx, event);
    }
};

/// Something to change. As JSON: `{"volume":{"direction":"output","percent":40}}`.
/// Nothing is returned: the change comes back as an event, like one made by any other program.
pub const Command = union(enum) {
    /// The topics someone is looking at right now, replacing the previous list. Figures that
    /// change without an event are kept fresh only for these.
    watch: []const Topic,
    /// Without a name, these mean the default device.
    volume: struct { direction: audio.Direction = .output, name: ?[]const u8 = null, percent: i32 },
    volume_step: i32,
    mute: struct { direction: audio.Direction = .output, name: ?[]const u8 = null },
    default_device: struct { direction: audio.Direction, name: []const u8 },
    brightness: i32,
    brightness_step: i32,
    keyboard_level: i32,
    keyboard_effect: struct { effect: keyboard.Effect, color: u24 },
    bluetooth_power: bool,
    bluetooth_scan,
    bluetooth_device: struct { action: bluetooth.Action, mac: []const u8 },
};

pub const System = struct {
    allocator: Allocator,
    io: std.Io,
    audio: ?*audio.Watcher,
    bluetooth: ?*bluetooth.Watcher,
    devices: ?*devices.Watcher,
    usage: ?*usage.Monitor,

    /// A source that can't start is left out; the others still work.
    pub fn start(allocator: Allocator, io: std.Io, listener: Listener) System {
        return .{
            .allocator = allocator,
            .io = io,
            .audio = audio.Watcher.start(allocator, io, listener) catch null,
            .bluetooth = bluetooth.Watcher.start(allocator, io, listener) catch null,
            .devices = devices.Watcher.start(allocator, io, listener) catch null,
            .usage = usage.Monitor.start(allocator, io, listener) catch null,
        };
    }

    /// No events arrive after this returns.
    pub fn stop(self: *System) void {
        if (self.usage) |s| s.stop();
        if (self.devices) |s| s.stop();
        if (self.bluetooth) |s| s.stop();
        if (self.audio) |s| s.stop();
        self.* = undefined;
    }

    /// Returns without waiting for the change to happen.
    pub fn run(self: *System, command: Command) !void {
        const a = self.allocator;
        switch (command) {
            .watch => |list| self.watch(.initMany(list)),
            .volume => |v| audio.setVolume(a, v.direction, v.name, v.percent),
            .volume_step => |delta| audio.stepVolume(a, delta),
            .mute => |m| audio.toggleMute(a, m.direction, m.name),
            .default_device => |d| audio.setDefault(a, d.direction, d.name),
            .brightness => |percent| backlight.set(a, self.io, percent),
            .brightness_step => |delta| backlight.step(a, self.io, delta),
            .keyboard_level => |level| if (self.devices) |s| s.keyboard.setLevel(level),
            .keyboard_effect => |e| if (self.devices) |s| s.keyboard.setEffect(e.effect, e.color),
            .bluetooth_power => |on| bluetooth.setPower(a, on),
            .bluetooth_scan => bluetooth.scan(a),
            .bluetooth_device => |d| if (self.bluetooth) |s| try s.act(d.action, d.mac),
        }
    }

    pub fn watch(self: *System, topics: Topics) void {
        if (self.devices) |s| s.watch(.{ .power = topics.contains(.power), .keyboard = topics.contains(.keyboard) });
        if (self.usage) |s| s.watch(topics.contains(.activity));
        if (self.bluetooth) |s| s.watch(topics.contains(.bluetooth));
    }
};

test "commands parse from JSON" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const parse = struct {
        fn parse(a: Allocator, text: []const u8) !Command {
            return std.json.parseFromSliceLeaky(Command, a, text, .{});
        }
    }.parse;
    const a = arena.allocator();
    const volume = (try parse(a, "{\"volume\":{\"direction\":\"input\",\"percent\":40}}")).volume;
    try std.testing.expect(volume.direction == .input and volume.percent == 40 and volume.name == null);
    try std.testing.expectEqualSlices(Topic, &.{ .power, .activity }, (try parse(a, "{\"watch\":[\"power\",\"activity\"]}")).watch);
    try std.testing.expect(try parse(a, "{\"bluetooth_scan\":{}}") == .bluetooth_scan);
    try std.testing.expectError(error.UnknownField, parse(a, "{\"reboot\":1}"));
}

test {
    _ = audio;
    _ = backlight;
    _ = bluetooth;
    _ = devices;
    _ = keyboard;
    _ = power;
    _ = usage;
}
