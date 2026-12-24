const std = @import("std");
const cli = @import("../cli.zig");
const fuse_mount = @import("../fuse_mount.zig");
const volume = @import("../volume.zig");
const zutil = @import("../zutil.zig");

const Alloc = std.mem.Allocator;

pub fn run(allocator: Alloc, args: []const []const u8) !u8 {
    if (args.len == 0) {
        cli.stderrPrint("md-archive umount: path required\n", .{});
        return 2;
    }
    var rc: u8 = 0;
    for (args) |arg| {
        if (arg.len == 0 or arg[0] == '-') continue;
        umountOne(allocator, arg) catch {
            rc = 1;
        };
    }
    return rc;
}

fn umountOne(allocator: Alloc, arg: []const u8) !void {
    const mp = try targetMountpoint(allocator, arg);
    defer allocator.free(mp);

    if (fuse_mount.checkMountStatus(allocator, mp) == .not_mounted) {
        cli.stderrPrint("md-archive umount: not mounted: {s}\n", .{mp});
        return error.NotMounted;
    }
    fuse_mount.unmount(allocator, mp, false) catch {
        fuse_mount.unmount(allocator, mp, true) catch |e| {
            cli.stderrPrint("md-archive umount: failed to unmount {s}\n", .{mp});
            return e;
        };
        cli.stderrPrint("md-archive umount: {s} is still in use; changes are saved once it is not\n", .{mp});
        return;
    };
    // Wait for the daemon to save and exit; it removes the directory. One that crashed leaves it.
    const lock = try fuse_mount.openLock(allocator, mp);
    defer lock.close(zutil.io);
    try lock.lock(zutil.io, .exclusive);
    std.Io.Dir.cwd().deleteDir(zutil.io, mp) catch {};
}

/// `arg` itself if it is a mountpoint, otherwise where the archive `arg` gets mounted.
fn targetMountpoint(allocator: Alloc, arg: []const u8) ![]u8 {
    if (isDir(arg)) {
        if (fuse_mount.checkMountStatus(allocator, arg) != .not_mounted) return allocator.dupe(u8, arg);
        return fuse_mount.defaultMountpoint(allocator, arg);
    }
    const first = try volume.resolveFirstVolume(allocator, arg);
    defer allocator.free(first);
    return fuse_mount.defaultMountpoint(allocator, first);
}

fn isDir(path: []const u8) bool {
    const stat = std.Io.Dir.cwd().statFile(zutil.io, path, .{}) catch return false;
    return stat.kind == .directory;
}
