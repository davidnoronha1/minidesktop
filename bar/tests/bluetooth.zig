const std = @import("std");
const bluetooth = @import("../src/sysinfo/bluetooth.zig");
const isAddress = bluetooth.isAddress;
const devicePath = bluetooth.devicePath;

test "isAddress accepts only MAC addresses" {
    try std.testing.expect(isAddress("00:11:22:33:44:59"));
    try std.testing.expect(!isAddress("00:11:22:33:44:5"));
    try std.testing.expect(!isAddress("--agent=xxxxxxxxx"));
}

test "devicePath" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("/org/bluez/hci0/dev_00_11_22_33_44_59", try devicePath(&buf, "/org/bluez/hci0", "00:11:22:33:44:59".*));
    try std.testing.expectError(error.NoAdapter, devicePath(&buf, "", "00:11:22:33:44:59".*));
}
