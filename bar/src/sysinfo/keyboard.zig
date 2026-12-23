//! The keyboard's backlight, and the effects of ASUS ones. `devices.zig` says when to read it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Listener = @import("sysinfo.zig").Listener;
const spawn = @import("spawn.zig");
const sysfs = @import("sysfs.zig");

/// The firmware's effect numbers.
pub const Effect = enum(u8) { static = 0, breathing = 1, cycle = 2, strobe = 3 };

pub const State = struct {
    level: u64,
    max: u64,
    /// `locked`: there are effects, but we may not write them.
    rgb: enum { none, locked, ready },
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

pub const Keyboard = struct {
    allocator: Allocator,
    io: std.Io,
    listener: Listener,
    /// Commands and events come from different threads.
    mutex: std.Io.Mutex = .init,
    /// The keyboard can't be asked for these, so they are what was last chosen here.
    effect: ?Effect = null,
    color: u24 = 0xffffff,

    fn read(self: *Keyboard, arena: Allocator) ?State {
        const dir = findDevice(arena, self.io) orelse return null;
        // Root's alone unless the udev rule in `udev/` is installed.
        const rgb = std.fmt.allocPrintSentinel(arena, "{s}/kbd_rgb_mode", .{dir}, 0) catch return null;
        return .{
            .level = sysfs.number(arena, self.io, dir, "brightness") orelse return null,
            .max = sysfs.number(arena, self.io, dir, "max_brightness") orelse return null,
            .rgb = if (std.c.access(rgb, std.c.F_OK) != 0) .none else if (std.c.access(rgb, std.c.W_OK) != 0) .locked else .ready,
            .effect = self.effect,
            .color = self.color,
        };
    }

    pub fn refresh(self: *Keyboard) void {
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.listener.send(.{ .keyboard = self.read(arena.allocator()) });
    }

    pub fn setLevel(self: *Keyboard, level: i32) void {
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const dir = findDevice(arena.allocator(), self.io) orelse return;
        var buf: [16]u8 = undefined;
        // brightnessctl stops at the highest level.
        const value = std.fmt.bufPrint(&buf, "{d}", .{@max(level, 0)}) catch return;
        spawn.spawnDetached(self.allocator, &.{ "brightnessctl", "-d", std.fs.path.basename(dir), "set", value }) catch {};
    }

    pub fn setEffect(self: *Keyboard, effect: Effect, color: u24) void {
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const dir = findDevice(arena.allocator(), self.io) orelse return;
        const path = std.fmt.allocPrintSentinel(arena.allocator(), "{s}/kbd_rgb_mode", .{dir}, 0) catch return;
        {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            var buf: [32]u8 = undefined;
            // "cmd mode red green blue speed"; cmd 1 has the firmware remember it.
            const line = std.fmt.bufPrint(&buf, "1 {d} {d} {d} {d} 1", .{
                @backingInt(effect), color >> 16, (color >> 8) & 0xff, color & 0xff,
            }) catch return;
            const fd = std.c.open(path, .{ .ACCMODE = .WRONLY, .CLOEXEC = true }, @as(std.c.mode_t, 0));
            if (fd < 0) return;
            defer _ = std.c.close(fd);
            if (std.c.write(fd, line.ptr, line.len) != line.len) return;
            self.effect = effect;
            self.color = color;
        }
        self.refresh();
    }
};
