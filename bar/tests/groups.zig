const std = @import("std");
const groups = @import("sysinfo").groups;
const Proc = groups.Proc;
const Usage = groups.Usage;
const Group = groups.Group;
const group = groups.group;

test "group follows parents up to a launcher and merges equal names" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const procs = [_]Proc{
        .{ .pid = 1, .ppid = 0, .comm = "runit", .cmdline = "runit" },
        .{ .pid = 2, .ppid = 0, .comm = "kthreadd", .cmdline = "" },
        .{ .pid = 3, .ppid = 2, .comm = "kworker", .cmdline = "" },
        .{ .pid = 10, .ppid = 1, .comm = "niri", .cmdline = "niri\x00--session" },
        .{ .pid = 20, .ppid = 15, .comm = "chromium", .cmdline = "/usr/lib/chromium/chromium\x00" },
        .{ .pid = 21, .ppid = 20, .comm = "chromium", .cmdline = "/usr/lib/chromium/chromium --type=zygote" },
        .{ .pid = 22, .ppid = 21, .comm = "chromium", .cmdline = "/usr/lib/chromium/chromium --type=renderer" },
        .{ .pid = 30, .ppid = 10, .comm = "foot", .cmdline = "foot" },
        .{ .pid = 31, .ppid = 30, .comm = "bash", .cmdline = "-bash" },
        .{ .pid = 32, .ppid = 31, .comm = "python3", .cmdline = "/usr/bin/python3\x00-I\x00/tmp/x.py" },
        .{ .pid = 40, .ppid = 1, .comm = "daemon-browser", .cmdline = "daemon-browser --type=gpu" },
        .{ .pid = 15, .ppid = 10, .comm = "md-launch", .cmdline = "md-launch" },
    };
    var usage: [procs.len]Usage = @splat(.{ .mem = 1 });
    usage[22 - 16].cpu = 5; // the renderer
    const list = try group(arena.allocator(), &procs, &usage, @import("../src/groups.zig").policy);

    const find = struct {
        fn f(l: []const Group, name: []const u8) Group {
            for (l) |g| if (std.mem.eql(u8, g.name, name)) return g;
            unreachable;
        }
    }.f;
    try std.testing.expectEqual(@as(u32, 3), find(list, "Chromium").count);
    try std.testing.expectEqual(@as(f64, 5), find(list, "Chromium").usage.cpu);
    try std.testing.expectEqual(@as(u32, 2), find(list, "Kernel").count);
    try std.testing.expectEqual(@as(u32, 1), find(list, "python3 x.py").count);
    try std.testing.expectEqual(@as(u32, 1), find(list, "bash").count);
    try std.testing.expectEqual(@as(u32, 2), find(list, "minidesktop").count);
}
