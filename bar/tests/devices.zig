const std = @import("std");
const devices = @import("../src/sysinfo/devices.zig");
const Changes = devices.Changes;

test "Changes.add picks out the subsystem" {
    var changes: Changes = .{};
    changes.add("change@/devices/pci/backlight/nvidia_0\x00ACTION=change\x00SUBSYSTEM=backlight\x00");
    try std.testing.expect(changes.backlight and !changes.power and !changes.keyboard);
    changes.add("change@/devices/pci/power_supply/BAT0\x00SUBSYSTEM=power_supply\x00");
    try std.testing.expect(changes.power and !changes.keyboard);
}
