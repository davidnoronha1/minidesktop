const std = @import("std");
const gpu = @import("sysinfo").gpu;

test "derives mode from mux and dgpu_disable bits" {
    try std.testing.expectEqual(gpu.Mode.nvidia, gpu.deriveMode(0, 0));
    try std.testing.expectEqual(gpu.Mode.nvidia, gpu.deriveMode(0, 1));
    try std.testing.expectEqual(gpu.Mode.hybrid, gpu.deriveMode(1, 0));
    try std.testing.expectEqual(gpu.Mode.integrated, gpu.deriveMode(1, 1));
    try std.testing.expectEqual(gpu.Mode.hybrid, gpu.deriveMode(null, 0));
    try std.testing.expectEqual(gpu.Mode.integrated, gpu.deriveMode(null, 1));
}

test "maps DRM PCI vendors to MUX polarity" {
    try std.testing.expectEqual(@as(?u8, 0), gpu.vendorToMux("0x10de"));
    try std.testing.expectEqual(@as(?u8, 1), gpu.vendorToMux("0x1002"));
    try std.testing.expectEqual(@as(?u8, 1), gpu.vendorToMux("0x8086"));
    try std.testing.expectEqual(@as(?u8, null), gpu.vendorToMux("0x1234"));
}

test "supportedModes reflects available sysfs controls" {
    try std.testing.expectEqualSlices(gpu.Mode, &.{ .integrated, .hybrid, .nvidia }, gpu.supportedModes(true, true));
    try std.testing.expectEqualSlices(gpu.Mode, &.{ .integrated, .hybrid }, gpu.supportedModes(false, true));
    try std.testing.expectEqualSlices(gpu.Mode, &.{ .hybrid, .nvidia }, gpu.supportedModes(true, false));
    try std.testing.expectEqualSlices(gpu.Mode, &.{}, gpu.supportedModes(false, false));
}

test "planWrite prevents disabling dGPU while booted on NVIDIA MUX" {
    try std.testing.expectError(error.RebootToHybridFirst, gpu.planWrite(.integrated, 0, true, true));

    const eco = try gpu.planWrite(.integrated, 1, true, true);
    try std.testing.expectEqual(@as(?u8, 1), eco.mux);
    try std.testing.expectEqual(@as(?u8, 1), eco.dgpu_disable);

    const hyb = try gpu.planWrite(.hybrid, 0, true, true);
    try std.testing.expectEqual(@as(?u8, 1), hyb.mux);
    try std.testing.expectEqual(@as(?u8, 0), hyb.dgpu_disable);

    const nv = try gpu.planWrite(.nvidia, 1, true, true);
    try std.testing.expectEqual(@as(?u8, 0), nv.mux);
    try std.testing.expectEqual(@as(?u8, 0), nv.dgpu_disable);
}
