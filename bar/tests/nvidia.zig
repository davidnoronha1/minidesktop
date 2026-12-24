const std = @import("std");
const nvidia = @import("../src/sysinfo/vendor/nvidia.zig");
const parseGpuQuery = nvidia.parseGpuQuery;
const parsePmon = nvidia.parsePmon;

test "parseGpuQuery reads MiB and tolerates a missing utilisation" {
    const g = parseGpuQuery("759, 4096, 24\n").?;
    try std.testing.expectEqual(@as(u64, 759 * 1024 * 1024), g.used);
    try std.testing.expectEqual(@as(u8, 24), g.busy);
    try std.testing.expectEqual(@as(u8, 0), parseGpuQuery("1, 2, [N/A]").?.busy);
    try std.testing.expect(parseGpuQuery("NVIDIA-SMI has failed") == null);
}

test "parsePmon takes pid and framebuffer columns" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const map = try parsePmon(arena.allocator(),
        \\# gpu         pid   type     fb   ccpm    command
        \\    0        983     G    110      0    niri
        \\    0       1562   C+G     99      0    zed-editor
        \\    0          -     -      -      -    -
        \\
    );
    try std.testing.expectEqual(@as(usize, 2), map.count());
    try std.testing.expectEqual(@as(?u64, 110 * 1024 * 1024), map.get(983));
}
