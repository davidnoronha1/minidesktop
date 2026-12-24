// Mountpoint naming, mount status detection, stale mount cleanup
// and fusermount3-based unmount. Mounting itself is done by libfuse (see fuse_fs.zig).

const std = @import("std");
const linux = std.os.linux;
const zutil = @import("zutil.zig");
const safety = @import("safety.zig");

const c = @import("c");

/// The folder for mounts and for data that must not reach a disk. In memory.
pub fn runtimeBaseDir(allocator: std.mem.Allocator) ![]u8 {
    if (c.getenv("XDG_RUNTIME_DIR")) |p| {
        const s = std.mem.span(p);
        if (s.len > 0) return std.fmt.allocPrint(allocator, "{s}/minidesktop", .{s});
    }
    const uid = c.getuid();
    return std.fmt.allocPrint(allocator, "/tmp/minidesktop-{d}", .{uid});
}

pub fn defaultMountpoint(allocator: std.mem.Allocator, archive_path: []const u8) ![]u8 {
    const rp = try realpathAlloc(allocator, archive_path);
    defer allocator.free(rp);

    const label = try safety.sanitizeMountLabel(allocator, zutil.basename(rp));
    defer allocator.free(label);

    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(rp, &digest, .{});
    const hex = std.fmt.bytesToHex(digest[0..4], .lower);

    const rt = try runtimeBaseDir(allocator);
    defer allocator.free(rt);
    return std.fmt.allocPrint(allocator, "{s}/archives/{s}-{s}", .{ rt, label, hex });
}

pub fn defaultCacheDir(allocator: std.mem.Allocator, mountpoint: []const u8) ![]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(mountpoint, &digest, .{});
    const hex = std.fmt.bytesToHex(digest[0..6], .lower);

    const rt = try runtimeBaseDir(allocator);
    defer allocator.free(rt);
    const pid = c.getpid();
    return std.fmt.allocPrint(allocator, "{s}/cache/{s}-{d}", .{ rt, hex, pid });
}

pub fn realpathAlloc(allocator: std.mem.Allocator, path: []const u8) ![]u8 {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const len = try std.Io.Dir.cwd().realPathFile(zutil.io, path, &buf);
    return allocator.dupe(u8, buf[0..len]);
}

pub const MountStatus = enum {
    not_mounted,
    mounted_alive,
    /// Its daemon has gone.
    mounted_stale,
};

/// STATX_ATTR_MOUNT_ROOT. std's `STATX_ATTR` has it at the wrong bit (Zig 0.17.1).
const mount_root: u64 = 0x2000;

pub fn checkMountStatus(allocator: std.mem.Allocator, mountpoint: []const u8) MountStatus {
    const path = allocator.dupeSentinel(u8, mountpoint, 0) catch return .not_mounted;
    defer allocator.free(path);
    var stat: linux.Statx = undefined;
    // Asks the daemon: the kernel's cached answer would hide that it has gone.
    return switch (linux.errno(linux.statx(linux.AT.FDCWD, path, linux.AT.STATX_FORCE_SYNC, .BASIC_STATS, &stat))) {
        .SUCCESS => if (@as(u64, @bitCast(stat.attributes)) & mount_root != 0) .mounted_alive else .not_mounted,
        .NOTCONN => .mounted_stale,
        else => .not_mounted,
    };
}

pub fn unmount(allocator: std.mem.Allocator, mountpoint: []const u8, lazy: bool) !void {
    const result = try std.process.run(allocator, zutil.io, .{
        .argv = &.{ "fusermount3", if (lazy) "-uz" else "-u", mountpoint },
    });
    defer allocator.free(result.stdout);
    defer allocator.free(result.stderr);
    if (result.term != .exited or result.term.exited != 0) return error.UnmountFailed;
}

/// Held by the daemon that serves `mountpoint` until it has saved everything and is gone.
pub fn openLock(allocator: std.mem.Allocator, mountpoint: []const u8) !std.Io.File {
    const path = try std.mem.concat(allocator, u8, &.{ mountpoint, ".lock" });
    defer allocator.free(path);
    return std.Io.Dir.cwd().createFile(zutil.io, path, .{ .read = true, .truncate = false, .permissions = .fromMode(0o600) });
}

/// Cleans up a stale ENOTCONN mountpoint and ensures the directory exists.
pub fn prepareMountpoint(allocator: std.mem.Allocator, mountpoint: []const u8) !MountStatus {
    const status = checkMountStatus(allocator, mountpoint);
    if (status == .mounted_alive) return .mounted_alive;
    if (status == .mounted_stale) {
        unmount(allocator, mountpoint, true) catch {};
    }
    _ = try std.Io.Dir.cwd().createDirPathStatus(zutil.io, mountpoint, .fromMode(0o700));
    return .not_mounted;
}
