const std = @import("std");
const usage = @import("../src/sysinfo/usage.zig");
const parseCpu = usage.parseCpu;
const parseKb = usage.parseKb;
const parsePidStat = usage.parsePidStat;

test "parseCpu counts iowait as idle" {
    const t = parseCpu("cpu  10 0 20 60 10 0 0 0 5 0\ncpu0 1 2 3\n").?;
    try std.testing.expectEqual(@as(u64, 100), t.total);
    try std.testing.expectEqual(@as(u64, 30), t.busy);
}

test "parsePidStat copes with parentheses in the name" {
    const s = parsePidStat("42 (a) b)) S 7 1 1 0 -1 0 0 0 0 0 11 4 0 0 20 0 1 0 999 0 0").?;
    try std.testing.expectEqualStrings("a) b)", s.comm);
    try std.testing.expectEqual(@as(u32, 7), s.ppid);
    try std.testing.expectEqual(@as(u64, 15), s.ticks);
    try std.testing.expectEqual(@as(u64, 999), s.start);
}

test "parseKb finds a line" {
    try std.testing.expectEqual(@as(?u64, 2048), parseKb("MemTotal:  4 kB\nMemAvailable:    2 kB\n", "MemAvailable:"));
}

test "recordSample keeps 2-minute buckets while updating the live tip" {
    const noop = struct {
        fn send(_: ?*anyopaque, _: @import("../src/sysinfo/sysinfo.zig").Event) void {}
    }.send;
    var monitor = usage.Monitor.init(std.testing.allocator, std.testing.io, .{ .ctx = null, .on_event = noop });
    defer monitor.deinit();
    monitor.sample_at = 10_000;
    monitor.history_at = 10_000;

    monitor.recordSample(.{ .cpu = 10, .mem = 20, .vram = 30, .gpu = 40 }, .{}, 10_000);
    try std.testing.expectEqual(@as(usize, 1), monitor.filled);
    try std.testing.expectEqual(@as(u8, 10), monitor.history[0].cpu);

    // Fast updates before the next 2 s bucket overwrite the live tip in place.
    monitor.recordSample(.{ .cpu = 25, .mem = 20, .vram = 30, .gpu = 40 }, .{}, 10_500);
    try std.testing.expectEqual(@as(usize, 1), monitor.filled);
    try std.testing.expectEqual(@as(u8, 25), monitor.history[0].cpu);

    // At the next 2 s boundary, a new bucket is appended.
    monitor.recordSample(.{ .cpu = 50, .mem = 20, .vram = 30, .gpu = 40 }, .{}, 12_000);
    try std.testing.expectEqual(@as(usize, 2), monitor.filled);
    try std.testing.expectEqual(@as(u8, 25), monitor.history[0].cpu);
    try std.testing.expectEqual(@as(u8, 50), monitor.history[1].cpu);
}

test "watch pulls sample deadline forward to watch_interval_ms" {
    const noop = struct {
        fn send(_: ?*anyopaque, _: @import("../src/sysinfo/sysinfo.zig").Event) void {}
    }.send;
    var monitor = usage.Monitor.init(std.testing.allocator, std.testing.io, .{ .ctx = null, .on_event = noop });
    defer monitor.deinit();
    monitor.sample_at = 10_000;
    monitor.seen_at = 8_500;

    monitor.watch(true, 8_600);
    try std.testing.expectEqual(@as(i64, 8_600 + usage.watch_interval_ms), monitor.sample_at);
    try std.testing.expect(monitor.gpu.wanted);
    try std.testing.expect(monitor.scan_at != null);

    monitor.watch(false, 8_700);
    try std.testing.expect(monitor.scan_at == null);
}
