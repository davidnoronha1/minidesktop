const std = @import("std");
const nothing_earbuds = @import("../src/sysinfo/vendor/nothing_earbuds.zig");
const parseReply = nothing_earbuds.parseReply;
const request = nothing_earbuds.request;

test "parseReply reads a CMF Buds answer with one bud present" {
    const reply = [_]u8{ 0x55, 0x60, 0x01, 0x07, 0x40, 0x03, 0x00, 0x01, 0x02, 0x03, 0x32, 0x51, 0x25 };
    const parts = parseReply(&reply).?;
    try std.testing.expectEqual(@as(u8, 50), parts.right.?.battery);
    try std.testing.expect(parts.left == null and parts.case == null);
    try std.testing.expect(parseReply(reply[0..9]) == null);
}

test "parseReply skips other frames and reads the charging bit" {
    const data = [_]u8{ 0x55, 0x00, 0x01, 0x01, 0xE0, 0x01, 0x00, 0x00, 0xff } ++
        [_]u8{ 0x55, 0x00, 0x01, 0x07, 0x40, 0x07, 0x00, 0x01, 0x03, 0x02, 0x5a, 0x03, 0x50, 0x04, 0xe4 };
    const parts = parseReply(&data).?;
    try std.testing.expectEqual(@as(u8, 90), parts.left.?.battery);
    try std.testing.expectEqual(@as(u8, 80), parts.right.?.battery);
    try std.testing.expect(parts.case.?.charging);
    try std.testing.expectEqual(@as(u8, 100), parts.case.?.battery);
}

test "parseReply reads a CMF Buds answer with both buds" {
    const reply = [_]u8{ 0x55, 0x60, 0x01, 0x07, 0x40, 0x05, 0x00, 0x01, 0x02, 0x02, 0x64, 0x03, 0x32, 0x9c, 0x82 };
    const parts = parseReply(&reply).?;
    try std.testing.expectEqual(@as(u8, 100), parts.left.?.battery);
    try std.testing.expectEqual(@as(u8, 50), parts.right.?.battery);
    try std.testing.expect(parts.case == null);
}

test "request is a framed battery query" {
    const frame = request(1);
    try std.testing.expectEqualSlices(u8, &.{ 0x55, 0x60, 0x01, 0x07, 0xc0, 0x00, 0x00, 0x01 }, frame[0..8]);
}
