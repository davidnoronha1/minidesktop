//! What the computer is doing: sound, screen and keyboard light, Bluetooth, Tailscale, batteries,
//! CPU, memory and VRAM. It knows nothing about who is asking: a program gives `System.start` a
//! listener, receives an `Event` whenever something changes, and changes things with `Command`s.
//!
//! Sources wait for the system to announce a change. The only figures read on a timer are the
//! ones Linux has no event for; each such place says why. The program lends its event loop
//! (`aerogel.Tasks`), whose worker does the slower work.

const std = @import("std");
const Allocator = std.mem.Allocator;
const aerogel = @import("aerogel");

pub const audio = @import("audio.zig");
pub const backlight = @import("backlight.zig");
pub const bluetooth = @import("bluetooth.zig");
pub const devices = @import("devices.zig");
pub const keyboard = @import("keyboard.zig");
const Sources = @import("sources.zig").Sources;
pub const power = @import("power.zig");
pub const spawn = @import("spawn.zig");
pub const tailscale = @import("tailscale.zig");
pub const usage = @import("usage.zig");
pub const os = @import("os.zig");

/// The latest value of one topic. Null: the computer has no such thing, or it can't be read.
pub const Event = union(enum) {
    audio: ?audio.State,
    backlight: ?backlight.State,
    bluetooth: ?bluetooth.State,
    keyboard: ?keyboard.State,
    power: []const power.Battery,
    tailscale: ?tailscale.State,
    /// CPU, memory and VRAM right now.
    usage: usage.Now,
    /// Their last two minutes, and the largest applications. Only sent while watched.
    activity: usage.Activity,
};

pub const Topic = std.meta.Tag(Event);
pub const Topics = std.EnumSet(Topic);

pub const Listener = struct {
    ctx: ?*anyopaque,
    /// Called from the two loops' threads, one call at a time per topic, and mustn't wait for
    /// long. The event's memory is only valid during the call, and an event may repeat the value before it.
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
    sources: ?*Sources,

    /// Events arrive while `loop` runs. If nothing can be started, commands still work and no events arrive.
    pub fn start(allocator: Allocator, io: std.Io, loop: *aerogel.Tasks, listener: Listener) System {
        return .{ .allocator = allocator, .io = io, .sources = Sources.start(allocator, io, loop, listener) catch null };
    }

    /// No events arrive after this returns.
    pub fn stop(self: *System) void {
        if (self.sources) |s| s.stop();
        self.* = undefined;
    }

    /// Returns without waiting for the change to happen.
    pub fn run(self: *System, command: Command) !void {
        const a = self.allocator;
        switch (command) {
            .watch => |list| try self.watch(.initMany(list)),
            .volume => |v| audio.setVolume(a, v.direction, v.name, v.percent),
            .volume_step => |delta| audio.stepVolume(a, self.io, delta),
            .mute => |m| audio.pactl(a, "mute", m.direction, m.name, "toggle"),
            .default_device => |d| audio.pactl(a, "default", d.direction, d.name, null),
            .brightness => |percent| backlight.set(a, self.io, percent),
            .brightness_step => |delta| backlight.step(a, self.io, delta),
            .keyboard_level => |level| keyboard.setLevel(a, self.io, level),
            .keyboard_effect => |e| if (self.sources) |s| try s.setEffect(.{ .effect = e.effect, .color = e.color }),
            .bluetooth_power => |on| if (self.sources) |s| try s.askBluetooth(.{ .power = on }),
            .bluetooth_scan => if (self.sources) |s| try s.askBluetooth(.scan),
            .bluetooth_device => |d| {
                if (!bluetooth.isAddress(d.mac)) return error.InvalidAddress;
                if (self.sources) |s| try s.askBluetooth(.{ .device = .{ .action = d.action, .mac = d.mac[0..17].* } });
            },
        }
    }

    pub fn watch(self: *System, topics: Topics) !void {
        if (self.sources) |s| try s.watch(topics);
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
    _ = tailscale;
    _ = usage;
    _ = @import("vendor/asus_keyboard.zig");
    _ = @import("vendor/nothing_earbuds.zig");
    _ = @import("vendor/nvidia.zig");
}
