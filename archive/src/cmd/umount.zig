const std = @import("std");
const cli = @import("../cli.zig");
const fuse_mount = @import("../fuse_mount.zig");
const volume = @import("../volume.zig");

const c = @import("c");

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
    const mp_z = try allocator.dupeSentinel(u8, mp, 0);
    defer allocator.free(mp_z);

    if (fuse_mount.checkMountStatus(allocator, mp) == .not_mounted) {
        cli.stderrPrint("md-archive umount: not mounted: {s}\n", .{mp});
        return error.NotMounted;
    }
    fuse_mount.unmount(allocator, mp, false) catch {
        fuse_mount.unmount(allocator, mp, true) catch |e| {
            cli.stderrPrint("md-archive umount: failed to unmount {s}\n", .{mp});
            return e;
        };
    };
    // Give the daemon a moment to exit, then remove the directory if empty.
    for (0..20) |_| {
        _ = c.usleep(50 * 1000);
        if (fuse_mount.checkMountStatus(allocator, mp) == .not_mounted) {
            _ = c.rmdir(mp_z.ptr);
            break;
        }
    }
}

/// `arg` itself if it is a mountpoint, otherwise where the archive `arg` gets mounted.
fn targetMountpoint(allocator: Alloc, arg: []const u8) ![]u8 {
    if (try isDir(allocator, arg)) {
        if (fuse_mount.checkMountStatus(allocator, arg) != .not_mounted) return allocator.dupe(u8, arg);
        return fuse_mount.defaultMountpoint(allocator, arg);
    }
    const first = try volume.resolveFirstVolume(allocator, arg);
    defer allocator.free(first);
    return fuse_mount.defaultMountpoint(allocator, first);
}

fn isDir(allocator: Alloc, path: []const u8) !bool {
    const z = try allocator.dupeSentinel(u8, path, 0);
    defer allocator.free(z);
    var st: c.struct_stat = undefined;
    return c.stat(z.ptr, &st) == 0 and c.S_ISDIR(st.st_mode);
}
