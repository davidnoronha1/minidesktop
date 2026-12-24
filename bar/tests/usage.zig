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
