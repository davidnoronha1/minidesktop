const std = @import("std");
const backlight = @import("sysinfo").backlight;
const calcPercent = backlight.calcPercent;

test "calcPercent rounds and clamps" {
    try std.testing.expectEqual(@as(u32, 0), calcPercent(0, 100).?);
    try std.testing.expectEqual(@as(u32, 50), calcPercent(50, 100).?);
    try std.testing.expectEqual(@as(u32, 100), calcPercent(150, 100).?);
    try std.testing.expect(calcPercent(10, 0) == null);
    try std.testing.expectEqual(@as(u32, 33), calcPercent(85, 255).?);
}
