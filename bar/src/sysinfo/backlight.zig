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

/// Laptops with two GPUs have a backlight for each, and only one drives the screen. A driver's own
/// is tied to a connector that says whether it's in use; the rest are ranked as the kernel's
/// documentation advises.
fn score(arena: Allocator, io: std.Io, path: []const u8) ?u32 {
    if (sysfs.text(arena, io, path, "device/enabled")) |enabled| {
        return if (std.mem.eql(u8, enabled, "enabled")) 10 else 0;
    }
    const kind = sysfs.text(arena, io, path, "type") orelse return 1;
    if (std.mem.eql(u8, kind, "firmware")) return 3;
    return if (std.mem.eql(u8, kind, "platform")) 2 else 1;
}

fn findDevice(arena: Allocator, io: std.Io) ?[:0]const u8 {
    return sysfs.findDevice(arena, io, "/sys/class/backlight", score);
}

pub fn read(arena: Allocator, io: std.Io) ?State {
    const dir = findDevice(arena, io) orelse return null;
    const now = sysfs.number(arena, io, dir, "brightness") orelse return null;
    const max = sysfs.number(arena, io, dir, "max_brightness") orelse return null;
    return .{ .percent = calcPercent(now, max) orelse return null };
}

/// Named, or brightnessctl would choose by itself and might not take the one that is read.
fn brightnessctl(allocator: Allocator, io: std.Io, value: []const u8) void {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const dir = findDevice(arena.allocator(), io) orelse return;
    spawn.spawnDetached(allocator, &.{ "brightnessctl", "-c", "backlight", "-d", std.fs.path.basename(dir), "set", value }) catch {};
}

pub fn step(allocator: Allocator, io: std.Io, delta: i32) void {
    if (delta == 0) return;
    brightnessctl(allocator, io, if (delta > 0) "+5%" else "5%-");
}

/// 1% at least, so the screen can't be turned black.
pub fn set(allocator: Allocator, io: std.Io, percent: i32) void {
    var buf: [8]u8 = undefined;
    const value = std.fmt.bufPrint(&buf, "{d}%", .{std.math.clamp(percent, 1, 100)}) catch return;
    brightnessctl(allocator, io, value);
}

test "calcPercent rounds and clamps" {
    try std.testing.expectEqual(@as(u32, 0), calcPercent(0, 100).?);
    try std.testing.expectEqual(@as(u32, 50), calcPercent(50, 100).?);
    try std.testing.expectEqual(@as(u32, 100), calcPercent(150, 100).?);
    try std.testing.expect(calcPercent(10, 0) == null);
    try std.testing.expectEqual(@as(u32, 33), calcPercent(85, 255).?);
}
