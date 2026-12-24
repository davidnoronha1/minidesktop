const std = @import("std");
const cli = @import("../cli.zig");
const mount = @import("mount.zig");
const fuse_mount = @import("../fuse_mount.zig");
const volume = @import("../volume.zig");
const zutil = @import("../zutil.zig");

const c = @import("c");

const Alloc = std.mem.Allocator;

const Option = enum { @"--idle-timeout" };

pub fn run(allocator: Alloc, args: []const []const u8) !u8 {
    var idle_timeout_sec: u64 = mount.default_idle_timeout_sec;
    var paths: std.ArrayList([]const u8) = .empty;
    defer paths.deinit(allocator);

    var it: cli.Args = .{ .rest = args };
    while (it.next()) |arg| switch (arg) {
        .path => |p| try paths.append(allocator, p),
        .option => |o| switch (std.meta.stringToEnum(Option, o) orelse {
            cli.stderrPrint("md-archive open: unknown option: {s}\n", .{o});
            return 2;
        }) {
            .@"--idle-timeout" => idle_timeout_sec = mount.parseIdleTimeout(it.value() orelse return 2),
        },
    };
    if (paths.items.len == 0) {
        cli.stderrPrint("md-archive open: at least one archive is required\n", .{});
        return 2;
    }

    const archives = try volume.deduplicateSelection(allocator, paths.items);
    defer {
        for (archives) |p| allocator.free(p);
        allocator.free(archives);
    }

    var rc: u8 = 0;
    for (archives) |p| {
        openOne(allocator, p, idle_timeout_sec) catch {
            rc = 1;
        };
    }
    return rc;
}

/// Mounts the archive if it is not mounted yet and shows it in Thunar. Reports its own errors.
fn openOne(allocator: Alloc, path: []const u8, idle_timeout_sec: u64) !void {
    try cli.ensureNotMissingVolume(allocator, path, false);
    const archive_real = cli.archiveRealPath(allocator, path) catch |e| {
        cli.stderrPrint("md-archive open: {s}: {s}\n", .{ path, @errorName(e) });
        cli.report(allocator, false, "Cannot open {s}: {s}", .{ path, @errorName(e) });
        return e;
    };
    defer allocator.free(archive_real);

    const mountpoint = try fuse_mount.defaultMountpoint(allocator, archive_real);
    defer allocator.free(mountpoint);

    const status = fuse_mount.prepareMountpoint(allocator, mountpoint) catch |e| {
        cli.stderrPrint("md-archive open: mountpoint failed: {s}\n", .{@errorName(e)});
        return e;
    };
    if (status != .mounted_alive) {
        const daemon_pid = mount.spawnDaemon(allocator, archive_real, idle_timeout_sec, mount.default_cache_cap_mb) catch |e| {
            cli.stderrPrint("md-archive open: failed to start mount daemon\n", .{});
            return e;
        };
        if (!mount.waitUntilReady(allocator, mountpoint, daemon_pid)) {
            cli.stderrPrint("md-archive open: mount did not become ready ({s})\n", .{mountpoint});
            cli.report(allocator, false, "Failed to mount {s}\n(is fusermount3 installed?)", .{zutil.basename(path)});
            return error.MountNotReady;
        }
    }
    launchThunar(allocator, mountpoint);
}

fn launchThunar(allocator: Alloc, mountpoint: []const u8) void {
    const mp_z = allocator.dupeSentinel(u8, mountpoint, 0) catch return;
    defer allocator.free(mp_z);
    const pid = c.fork();
    if (pid < 0) return;
    if (pid == 0) {
        _ = c.setsid();
        const pid2 = c.fork();
        if (pid2 < 0) c._exit(127);
        if (pid2 > 0) c._exit(0);
        // So the caller never blocks on Thunar holding its pipes.
        mount.detachStdio();
        for ([_][*:0]const u8{ "thunar", "xdg-open" }) |prog| {
            var argv = [_:null]?[*:0]const u8{ prog, mp_z.ptr };
            _ = c.execvp(prog, @ptrCast(&argv));
        }
        c._exit(127);
    }
    _ = c.waitpid(pid, null, 0);
}
