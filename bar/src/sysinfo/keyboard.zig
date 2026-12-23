//! The keyboard's backlight, and the effects of those that have them. `devices.zig` says when
//! to read it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Listener = @import("sysinfo.zig").Listener;
const spawn = @import("spawn.zig");
const sysfs = @import("sysfs.zig");
const asus = @import("vendor/asus_keyboard.zig");

pub const Effect = asus.Effect;

pub const State = struct {
    level: u64,
    max: u64,
    rgb: asus.Access,
    effect: ?Effect = null,
    color: u24 = 0xffffff,
};

/// `asus::kbd_backlight`, `tpacpi::kbd_backlight`, ...
fn isKeyboard(_: Allocator, _: std.Io, path: []const u8) ?u32 {
    return if (std.mem.endsWith(u8, path, "kbd_backlight")) 1 else null;
}

pub fn findDevice(arena: Allocator, io: std.Io) ?[:0]const u8 {
    return sysfs.findDevice(arena, io, "/sys/class/leds", isKeyboard);
}

pub fn setLevel(allocator: Allocator, io: std.Io, level: i32) void {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const dir = findDevice(arena.allocator(), io) orelse return;
    var buf: [16]u8 = undefined;
    // brightnessctl stops at the highest level.
    const value = std.fmt.bufPrint(&buf, "{d}", .{@max(level, 0)}) catch return;
    spawn.spawnDetached(allocator, &.{ "brightnessctl", "-d", std.fs.path.basename(dir), "set", value }) catch {};
}

pub const Keyboard = struct {
    allocator: Allocator,
    io: std.Io,
    listener: Listener,
    /// The keyboard can't be asked for these, so they are what was last chosen here.
    effect: ?Effect = null,
    color: u24 = 0xffffff,

    fn read(self: *Keyboard, arena: Allocator) ?State {
        const dir = findDevice(arena, self.io) orelse return null;
        return .{
            .level = sysfs.number(arena, self.io, dir, "brightness") orelse return null,
            .max = sysfs.number(arena, self.io, dir, "max_brightness") orelse return null,
            .rgb = asus.access(arena, dir),
            .effect = self.effect,
            .color = self.color,
        };
    }

    pub fn refresh(self: *Keyboard) void {
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        self.listener.send(.{ .keyboard = self.read(arena.allocator()) });
    }

    pub fn setEffect(self: *Keyboard, effect: Effect, color: u24) void {
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const dir = findDevice(arena.allocator(), self.io) orelse return;
        if (!asus.setEffect(arena.allocator(), dir, effect, color)) return;
        self.effect = effect;
        self.color = color;
        self.refresh();
    }
};
