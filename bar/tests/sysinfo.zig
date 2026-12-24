const std = @import("std");
const sysinfo_mod = @import("../src/sysinfo/sysinfo.zig");
const Command = sysinfo_mod.Command;
const Topic = sysinfo_mod.Topic;
const Allocator = std.mem.Allocator;

test "commands parse from JSON" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const parse = struct {
        fn parse(a: Allocator, text: []const u8) !Command {
            return std.json.parseFromSliceLeaky(Command, a, text, .{});
        }
    }.parse;
    const a = arena.allocator();
    const volume = (try parse(a, "{\"volume\":{\"direction\":\"input\",\"percent\":40}}")).volume;
    try std.testing.expect(volume.direction == .input and volume.percent == 40 and volume.name == null);
    const playback = (try parse(a, "{\"playback_volume\":{\"index\":12,\"percent\":40}}")).playback_volume;
    try std.testing.expect(playback.index == 12 and playback.percent == 40);
    try std.testing.expectEqual(@as(u32, 12), (try parse(a, "{\"playback_mute\":12}")).playback_mute);
    try std.testing.expectEqualSlices(Topic, &.{ .power, .activity }, (try parse(a, "{\"watch\":[\"power\",\"activity\"]}")).watch);
    try std.testing.expect(try parse(a, "{\"bluetooth_scan\":{}}") == .bluetooth_scan);
    try std.testing.expectError(error.UnknownField, parse(a, "{\"reboot\":1}"));
}
