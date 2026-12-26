const std = @import("std");
const groups = @import("sysinfo").groups;
pub const policy: groups.Policy = .{ .extra_launchers = &.{"md-launch"}, .label = label };

fn label(p: groups.Proc, name: []const u8) ?[]const u8 {
    // md-bar's own processes, and the aerogel browser it shares with the other tools.
    if (std.mem.startsWith(u8, name, "md-") or std.mem.startsWith(u8, name, "aerogel") or
        std.mem.startsWith(u8, name, "daemon-browser") or
        std.mem.indexOf(u8, p.cmdline, "/aerogel/daemon-browser") != null) return "minidesktop";
    return null;
}
