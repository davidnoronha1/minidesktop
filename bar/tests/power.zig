const std = @import("std");
const power = @import("../src/sysinfo/power.zig");
const Battery = power.Battery;
const derive = power.derive;

test "derive computes health, power and time left from charge values" {
    var info: Battery = .{ .name = "BAT1", .status = "Discharging" };
    derive(&info, .{
        .charge_now = 2_000_000,
        .charge_full = 4_000_000,
        .charge_full_design = 5_000_000,
        .current_now = 1_000_000,
        .voltage_now = 16_000_000,
        .voltage_min_design = 15_000_000,
    });
    try std.testing.expectApproxEqAbs(@as(f64, 80), info.health.?, 0.01);
    try std.testing.expectApproxEqAbs(@as(f64, 60), info.full_wh.?, 0.01);
    try std.testing.expectApproxEqAbs(@as(f64, 16), info.watts.?, 0.01);
    try std.testing.expectEqual(@as(?u64, 120), info.minutes);
}

test "derive mixes charge with power" {
    var info: Battery = .{ .name = "BAT0", .status = "Charging" };
    derive(&info, .{ .charge_now = 2_000_000, .charge_full = 4_000_000, .power_now = 30_000_000, .voltage_now = 15_000_000 });
    try std.testing.expectEqual(@as(?u64, 60), info.minutes);
}

test "derive gives no time left when full" {
    var info: Battery = .{ .name = "BAT0", .status = "Full" };
    derive(&info, .{ .energy_now = 50, .energy_full = 50, .power_now = 0 });
    try std.testing.expectEqual(@as(?u64, null), info.minutes);
}
