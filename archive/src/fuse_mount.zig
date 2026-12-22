// Unprivileged FUSE mounting via fusermount3 + _FUSE_COMMFD socketpair protocol,
// plus mountpoint naming, reuse detection, and stale mount (ENOTCONN) cleanup.

const std = @import("std");
const zutil = @import("zutil.zig");
const safety = @import("safety.zig");

const c = @import("c");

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

    const base = if (std.mem.lastIndexOfScalar(u8, rp, '/')) |idx| rp[idx + 1 ..] else rp;
    const label = try safety.sanitizeMountLabel(allocator, base);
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
    const z = try zutil.dupeZ(allocator, path);
    defer allocator.free(z);
    const rp = c.realpath(z.ptr, null) orelse return error.FileNotFound;
    defer c.free(rp);
    return allocator.dupe(u8, std.mem.span(rp));
}

pub fn ensureDir(path: []const u8) !void {
    var buf: [4096]u8 = undefined;
    if (path.len >= buf.len) return error.PathTooLong;
    @memcpy(buf[0..path.len], path);
    buf[path.len] = 0;

    var i: usize = 1;
    while (i <= path.len) : (i += 1) {
        if (i == path.len or buf[i] == '/') {
            const saved = buf[i];
            buf[i] = 0;
            const rc = c.mkdir(&buf, 0o700);
            if (rc != 0 and std.c._errno().* != c.EEXIST) {
                const e = std.c._errno().*;
                buf[i] = saved;
                if (e == c.ENOTCONN) return error.StaleMount;
                return error.IoError;
            }
            buf[i] = saved;
        }
    }
}

/// Checks if `mountpoint` is currently mounted (via /proc/self/mountinfo) and whether
/// it is alive or stale (ENOTCONN).
pub const MountStatus = enum { not_mounted, mounted_alive, mounted_stale };

/// Unescapes mountinfo octal sequences (\040, \011, \012, \134).
fn unescapeMountinfo(allocator: std.mem.Allocator, s: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var i: usize = 0;
    while (i < s.len) {
        if (s[i] == '\\' and i + 3 < s.len) {
            const oct = s[i + 1 .. i + 4];
            if (std.fmt.parseInt(u8, oct, 8)) |byte| {
                try out.append(allocator, byte);
                i += 4;
                continue;
            } else |_| {}
        }
        try out.append(allocator, s[i]);
        i += 1;
    }
    return try out.toOwnedSlice(allocator);
}

pub fn checkMountStatus(allocator: std.mem.Allocator, mountpoint: []const u8) MountStatus {
    const fd = c.open("/proc/self/mountinfo", c.O_RDONLY | c.O_CLOEXEC);
    if (fd < 0) return .not_mounted;
    defer _ = c.close(fd);

    var buf: [65536]u8 = undefined;
    var content: std.ArrayList(u8) = .empty;
    defer content.deinit(allocator);
    while (true) {
        const n = c.read(fd, &buf, buf.len);
        if (n <= 0) break;
        content.appendSlice(allocator, buf[0..@intCast(n)]) catch break;
    }

    var found = false;
    var lines = std.mem.splitScalar(u8, content.items, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        // mountinfo fields: id parent major:minor root mountpoint ...
        var fields = std.mem.splitScalar(u8, line, ' ');
        _ = fields.next();
        _ = fields.next();
        _ = fields.next();
        _ = fields.next();
        const mp_raw = fields.next() orelse continue;
        const mp = unescapeMountinfo(allocator, mp_raw) catch continue;
        defer allocator.free(mp);
        if (std.mem.eql(u8, mp, mountpoint)) {
            found = true;
            break;
        }
    }
    if (!found) return .not_mounted;

    const mp_z = zutil.dupeZ(allocator, mountpoint) catch return .mounted_alive;
    defer allocator.free(mp_z);
    var st: c.struct_stat = undefined;
    if (c.stat(mp_z.ptr, &st) != 0) {
        if (std.c._errno().* == c.ENOTCONN) return .mounted_stale;
    }
    return .mounted_alive;
}

/// Unmounts `mountpoint` using fusermount3 (-u, falling back to -uz if lazy).
pub fn unmount(allocator: std.mem.Allocator, mountpoint: []const u8, lazy: bool) !void {
    const mp_z = try zutil.dupeZ(allocator, mountpoint);
    defer allocator.free(mp_z);
    const flag: [*:0]const u8 = if (lazy) "-uz" else "-u";

    const pid = c.fork();
    if (pid < 0) return error.ForkFailed;
    if (pid == 0) {
        var argv = [_:null]?[*:0]const u8{ "fusermount3", flag, mp_z.ptr };
        _ = c.execvp("fusermount3", @ptrCast(&argv));
        c._exit(127);
    }
    var wstatus: c_int = 0;
    _ = c.waitpid(pid, &wstatus, 0);
    const code: i32 = if ((wstatus & 0x7f) == 0) (wstatus >> 8) & 0xff else -1;
    if (code != 0) return error.UnmountFailed;
}

/// Cleans up a stale ENOTCONN mountpoint and ensures the directory exists.
pub fn prepareMountpoint(allocator: std.mem.Allocator, mountpoint: []const u8) !MountStatus {
    const status = checkMountStatus(allocator, mountpoint);
    if (status == .mounted_alive) return .mounted_alive;
    if (status == .mounted_stale) {
        unmount(allocator, mountpoint, true) catch {};
    }
    ensureDir(mountpoint) catch |err| {
        if (err == error.StaleMount) {
            unmount(allocator, mountpoint, true) catch {};
            try ensureDir(mountpoint);
        } else {
            return err;
        }
    };
    return .not_mounted;
}

/// Mounts a read-only FUSE filesystem at `mountpoint` via fusermount3 and
/// receives the /dev/fuse file descriptor over an AF_UNIX socketpair (_FUSE_COMMFD).
pub fn mountFuse(allocator: std.mem.Allocator, mountpoint: []const u8, fsname: []const u8) !i32 {
    var sv: [2]c_int = undefined;
    if (c.socketpair(c.AF_UNIX, c.SOCK_STREAM, 0, &sv) != 0) return error.SocketPairFailed;
    errdefer {
        _ = c.close(sv[0]);
        _ = c.close(sv[1]);
    }

    const opts = try std.fmt.allocPrint(allocator, "ro,nosuid,nodev,subtype=md-archive,fsname={s}", .{fsname});
    defer allocator.free(opts);
    const opts_z = try zutil.dupeZ(allocator, opts);
    defer allocator.free(opts_z);
    const mp_z = try zutil.dupeZ(allocator, mountpoint);
    defer allocator.free(mp_z);

    var fd_env_buf: [64]u8 = undefined;
    const fd_str = try std.fmt.bufPrintSentinel(&fd_env_buf, "{d}", .{sv[1]}, 0);

    const pid = c.fork();
    if (pid < 0) return error.ForkFailed;
    if (pid == 0) {
        _ = c.close(sv[0]);
        // Clear FD_CLOEXEC on sv[1] so fusermount3 inherits it
        const fl = c.fcntl(sv[1], c.F_GETFD, @as(c_int, 0));
        if (fl >= 0) {
            _ = c.fcntl(sv[1], c.F_SETFD, fl & ~c.FD_CLOEXEC);
        }
        _ = c.setenv("_FUSE_COMMFD", fd_str.ptr, 1);
        var argv = [_:null]?[*:0]const u8{ "fusermount3", "-o", opts_z.ptr, "--", mp_z.ptr };
        _ = c.execvp("fusermount3", @ptrCast(&argv));
        c._exit(127);
    }

    _ = c.close(sv[1]);
    sv[1] = -1;

    // Receive fd via SCM_RIGHTS
    var data_byte: u8 = 0;
    var iov = c.struct_iovec{
        .iov_base = &data_byte,
        .iov_len = 1,
    };
    const cmsg_space = c.CMSG_SPACE(@sizeOf(c_int));
    var cmsg_buf: [64]u8 align(@alignOf(c.struct_cmsghdr)) = std.mem.zeroes([64]u8);

    var msg = std.mem.zeroes(c.struct_msghdr);
    msg.msg_iov = &iov;
    msg.msg_iovlen = 1;
    msg.msg_control = &cmsg_buf;
    msg.msg_controllen = cmsg_space;

    const rlen = c.recvmsg(sv[0], &msg, 0);
    _ = c.close(sv[0]);
    sv[0] = -1;

    var wstatus: c_int = 0;
    _ = c.waitpid(pid, &wstatus, 0);
    const code: i32 = if ((wstatus & 0x7f) == 0) (wstatus >> 8) & 0xff else -1;
    if (code != 0 or rlen <= 0) return error.MountFailed;

    const cmsg = c.CMSG_FIRSTHDR(&msg) orelse return error.MountFailed;
    if (cmsg.*.cmsg_level != c.SOL_SOCKET or cmsg.*.cmsg_type != c.SCM_RIGHTS) {
        return error.MountFailed;
    }
    var fuse_fd: c_int = -1;
    const data_ptr: [*]const u8 = @as([*]const u8, @ptrCast(cmsg)) + @sizeOf(c.cmsghdr);
    @memcpy(std.mem.asBytes(&fuse_fd), data_ptr[0..@sizeOf(c_int)]);
    if (fuse_fd < 0) return error.MountFailed;
    return fuse_fd;
}
