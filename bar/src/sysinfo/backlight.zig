//! Screen brightness. `devices.zig` says when to read it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const spawn = @import("spawn.zig");
const sysfs = @import("sysfs.zig");

pub const State = struct {
    percent: u32,
};

pub fn calcPercent(brightness: u64, max_brightness: u64) ?u32 {
    if (max_brightness == 0) return null;
    const pct = (brightness * 100 + max_brightness / 2) / max_brightness;
    return @intCast(@min(pct, 100));
}

fn any(_: []const u8) bool {
    return true;
}

pub fn read(arena: Allocator, io: std.Io) ?State {
    const dir = sysfs.findDevice(arena, io, "/sys/class/backlight", &.{ "intel_backlight", "amdgpu_bl0" }, any) orelse return null;
    const now = sysfs.number(arena, io, dir, "brightness") orelse return null;
    const max = sysfs.number(arena, io, dir, "max_brightness") orelse return null;
    return .{ .percent = calcPercent(now, max) orelse return null };
}

pub fn step(allocator: Allocator, delta: i32) void {
    if (delta == 0) return;
    const amount = if (delta > 0) "+5%" else "5%-";
    spawn.spawnDetached(allocator, &.{ "brightnessctl", "-c", "backlight", "set", amount }) catch {};
}

/// 1% at least, so the screen can't be turned black.
pub fn set(allocator: Allocator, percent: i32) void {
    var buf: [8]u8 = undefined;
    const value = std.fmt.bufPrint(&buf, "{d}%", .{std.math.clamp(percent, 1, 100)}) catch return;
    spawn.spawnDetached(allocator, &.{ "brightnessctl", "-c", "backlight", "set", value }) catch {};
}

test "calcPercent rounds and clamps" {
    try std.testing.expectEqual(@as(u32, 0), calcPercent(0, 100).?);
    try std.testing.expectEqual(@as(u32, 50), calcPercent(50, 100).?);
    try std.testing.expectEqual(@as(u32, 100), calcPercent(150, 100).?);
    try std.testing.expect(calcPercent(10, 0) == null);
    try std.testing.expectEqual(@as(u32, 33), calcPercent(85, 255).?);
}
