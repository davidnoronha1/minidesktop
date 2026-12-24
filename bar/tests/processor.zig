const std = @import("std");
const processor = @import("../src/sysinfo/processor.zig");

test "record measures each thread between readings" {
    var monitor: processor.Monitor = .{ .allocator = std.testing.allocator, .io = std.testing.io, .listener = undefined };
    defer monitor.deinit();
    try monitor.record("cpu  9 9 9 9\ncpu0 10 0 10 80 0 0 0 0 0 0\ncpu2 0 0 0 100 0 0 0 0 0 0\nintr 1 2\n");
    // cpu1 was switched on in between.
    try monitor.record("cpu  9 9 9 9\ncpu0 40 0 30 130 0 0 0 0 0 0\ncpu1 5 0 0 5 0 0 0 0\ncpu2 0 0 0 200 0 0 0 0 0 0\n");
    try std.testing.expectEqual(3, monitor.tracks.count());
    try std.testing.expectEqual(50, monitor.tracks.get(0).?.used);
    try std.testing.expectEqual(0, monitor.tracks.get(1).?.used);
    try std.testing.expectEqual(0, monitor.tracks.get(2).?.used);
}
