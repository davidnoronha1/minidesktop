//! The ASUS keyboard backlight, shown in the brightness panel and read when that opens.

const std = @import("std");
const Allocator = std.mem.Allocator;
const state_mod = @import("state.zig");
const spawn_mod = @import("spawn.zig");
const backlight = @import("backlight.zig");

const keyboard_name = "asus::kbd_backlight";
const keyboard_dir = "/sys/class/leds/" ++ keyboard_name;
/// Root's alone unless the udev rule in `udev/` is installed.
const rgb_path = keyboard_dir ++ "/kbd_rgb_mode";

/// The firmware's effect numbers.
pub const Effect = enum(u8) { static = 0, breathing = 1, cycle = 2, strobe = 3 };

pub const Keyboard = struct {
    allocator: Allocator,
    io: std.Io,
    store: *state_mod.Store,
    mutex: std.Io.Mutex = .init,
    /// The keyboard can't be asked for these, so they are what was last chosen here.
    effect: ?Effect = null,
    color: u24 = 0xffffff,

    fn number(self: *Keyboard, arena: Allocator, path: []const u8) ?u64 {
        const text = std.Io.Dir.cwd().readFileAlloc(self.io, path, arena, .limited(64)) catch return null;
        return backlight.parseU64Text(text);
    }

    fn read(self: *Keyboard, arena: Allocator) ?state_mod.Keyboard {
        return .{
            .level = self.number(arena, keyboard_dir ++ "/brightness") orelse return null,
            .max = self.number(arena, keyboard_dir ++ "/max_brightness") orelse return null,
            .rgb = if (std.c.access(rgb_path, std.c.F_OK) != 0) .none else if (std.c.access(rgb_path, std.c.W_OK) != 0) .locked else .ready,
            .effect = if (self.effect) |e| @tagName(e) else null,
            .color = self.color,
        };
    }

    pub fn refresh(self: *Keyboard) void {
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.store.setKeyboard(self.read(arena.allocator())) catch {};
    }

    pub fn setLevel(self: *Keyboard, level: i32) void {
        var buf: [8]u8 = undefined;
        const value = std.fmt.bufPrint(&buf, "{d}", .{std.math.clamp(level, 0, 3)}) catch return;
        const out = spawn_mod.runCapture(self.allocator, self.io, &.{ "brightnessctl", "-d", keyboard_name, "set", value }, 4096) catch return;
        self.allocator.free(out);
        self.refresh();
    }

    pub fn setEffect(self: *Keyboard, effect: Effect, color: u24) void {
        {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            var buf: [32]u8 = undefined;
            // "cmd mode red green blue speed"; cmd 1 has the firmware remember it.
            const line = std.fmt.bufPrint(&buf, "1 {d} {d} {d} {d} 1", .{
                @backingInt(effect), color >> 16, (color >> 8) & 0xff, color & 0xff,
            }) catch return;
            const fd = std.c.open(rgb_path, .{ .ACCMODE = .WRONLY }, @as(std.c.mode_t, 0));
            if (fd < 0) return;
            defer _ = std.c.close(fd);
            if (std.c.write(fd, line.ptr, line.len) != line.len) return;
            self.effect = effect;
            self.color = color;
        }
        self.refresh();
    }
};
