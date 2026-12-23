//! The lighting effects of ASUS keyboards: the kernel's `kbd_rgb_mode` file, beside the
//! ordinary brightness one that `keyboard.zig` handles.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The firmware's effect numbers.
pub const Effect = enum(u8) { static = 0, breathing = 1, cycle = 2, strobe = 3 };

/// `locked`: there are effects, but we may not write them.
pub const Access = enum { none, locked, ready };

fn modePath(arena: Allocator, dir: []const u8) ?[:0]const u8 {
    return std.fmt.allocPrintSentinel(arena, "{s}/kbd_rgb_mode", .{dir}, 0) catch null;
}

/// Of the keyboard at `dir`. Root's alone unless the udev rule in `udev/` is installed.
pub fn access(arena: Allocator, dir: []const u8) Access {
    const path = modePath(arena, dir) orelse return .none;
    if (std.c.access(path, std.c.F_OK) != 0) return .none;
    return if (std.c.access(path, std.c.W_OK) != 0) .locked else .ready;
}

/// False if it couldn't be written.
pub fn setEffect(arena: Allocator, dir: []const u8, effect: Effect, color: u24) bool {
    const path = modePath(arena, dir) orelse return false;
    var buf: [32]u8 = undefined;
    // "cmd mode red green blue speed"; cmd 1 has the firmware remember it.
    const line = std.fmt.bufPrint(&buf, "1 {d} {d} {d} {d} 1", .{
        @backingInt(effect), color >> 16, (color >> 8) & 0xff, color & 0xff,
    }) catch return false;
    const fd = std.c.open(path, .{ .ACCMODE = .WRONLY, .CLOEXEC = true }, @as(std.c.mode_t, 0));
    if (fd < 0) return false;
    defer _ = std.c.close(fd);
    return std.c.write(fd, line.ptr, line.len) == line.len;
}
