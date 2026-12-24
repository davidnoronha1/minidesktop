const std = @import("std");
const cli = @import("../cli.zig");
const sz = @import("../sevenzip.zig");

pub fn run(allocator: std.mem.Allocator, args: []const []const u8) !u8 {
    if (args.len == 0) {
        cli.stderrPrint("md-archive list: archive path required\n", .{});
        return 1;
    }
    const path = args[0];
    const archive_real = cli.archiveRealPath(allocator, path) catch |e| {
        cli.stderrPrint("md-archive list: {s}: {s}\n", .{ path, cli.friendlyError(e, "") });
        return 1;
    };
    defer allocator.free(archive_real);

    var err_buf: [512]u8 = undefined;
    var pw: cli.Password = .{ .allocator = allocator, .archive_path = archive_real };
    defer pw.deinit();
    var arc = pw.openArchive(&err_buf) catch |e| {
        cli.stderrPrint("md-archive list: {s}: {s}\n", .{ path, cli.friendlyError(e, std.mem.sliceTo(&err_buf, 0)) });
        return 1;
    };
    defer arc.deinit();
    listEntries(&arc);
    return 0;
}

fn listEntries(arc: *const sz.Archive) void {
    var total: u64 = 0;
    var count: u64 = 0;
    for (arc.entries) |e| {
        if (e.unsafe_path) continue;
        count += 1;
        total += e.size;
        const kind: []const u8 = if (e.is_dir) "d" else if (e.is_symlink) "l" else "-";
        const enc: []const u8 = if (e.is_encrypted) " encrypted" else "";
        const sol: []const u8 = if (e.is_solid) " solid" else "";
        cli.stdoutPrint("{s} {d:>12} {s}{s}{s}\n", .{ kind, e.size, e.path, enc, sol });
    }
    cli.stdoutPrint("{d} entries, {d} bytes\n", .{ count, total });
}
