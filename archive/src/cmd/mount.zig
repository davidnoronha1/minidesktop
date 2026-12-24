const std = @import("std");
const cli = @import("../cli.zig");
const dialog = @import("../dialog.zig");
const fuse_fs = @import("../fuse_fs.zig");
const fuse_mount = @import("../fuse_mount.zig");
const safety = @import("../safety.zig");
const sync = @import("../sync.zig");
const sz = @import("../sevenzip.zig");
const zutil = @import("../zutil.zig");

const c = @import("c");

const Alloc = std.mem.Allocator;

pub const default_idle_timeout_sec: u64 = 300;
pub const default_cache_cap_mb: u64 = safety.Limits.default_cache_cap / (1024 * 1024);

pub fn parseIdleTimeout(s: []const u8) u64 {
    return std.fmt.parseInt(u64, s, 10) catch default_idle_timeout_sec;
}

pub fn run(allocator: Alloc, args: []const []const u8) !u8 {
    var foreground = false;
    var idle_timeout_sec = default_idle_timeout_sec;
    var cache_cap_mb = default_cache_cap_mb;
    var archive_path: ?[]const u8 = null;

    // Not cli.Args: mount has no `--`.
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (std.mem.eql(u8, a, "--foreground")) {
            foreground = true;
        } else if (std.mem.eql(u8, a, "--idle-timeout")) {
            i += 1;
            if (i >= args.len) return error.InvalidArg;
            idle_timeout_sec = parseIdleTimeout(args[i]);
        } else if (std.mem.eql(u8, a, "--cache-cap-mb")) {
            i += 1;
            if (i >= args.len) return error.InvalidArg;
            cache_cap_mb = @max(1, std.fmt.parseInt(u64, args[i], 10) catch default_cache_cap_mb);
        } else if (std.mem.startsWith(u8, a, "-")) {
            cli.stderrPrint("md-archive mount: unknown option: {s}\n", .{a});
            return 2;
        } else {
            archive_path = a;
        }
    }

    const path = archive_path orelse {
        cli.stderrPrint("md-archive mount: missing archive path\n", .{});
        return 2;
    };

    try cli.ensureNotMissingVolume(allocator, path, false);

    const archive_real = cli.archiveRealPath(allocator, path) catch |err| {
        cli.stderrPrint("md-archive: cannot resolve path '{s}': {s}\n", .{ path, @errorName(err) });
        return 1;
    };
    defer allocator.free(archive_real);

    const mountpoint = fuse_mount.defaultMountpoint(allocator, archive_real) catch {
        cli.stderrPrint("md-archive: failed to compute mountpoint\n", .{});
        return 1;
    };
    defer allocator.free(mountpoint);

    const status = fuse_mount.prepareMountpoint(allocator, mountpoint) catch |err| {
        cli.stderrPrint("md-archive: cannot prepare mountpoint '{s}': {s}\n", .{ mountpoint, @errorName(err) });
        return 1;
    };
    if (status != .mounted_alive) {
        if (foreground) return serve(allocator, archive_real, mountpoint, idle_timeout_sec, cache_cap_mb);

        const daemon_pid = spawnDaemon(allocator, archive_real, idle_timeout_sec, cache_cap_mb) catch {
            cli.stderrPrint("md-archive: failed to start mount daemon\n", .{});
            return 1;
        };
        if (!waitUntilReady(allocator, mountpoint, daemon_pid)) {
            cli.stderrPrint("md-archive: mount did not become ready: {s}\n", .{mountpoint});
            return 1;
        }
    }
    cli.stdoutPrint("{s}\n", .{mountpoint});
    return 0;
}

/// Starts `md-archive mount --foreground` in its own session.
pub fn spawnDaemon(allocator: Alloc, archive_real: []const u8, idle_timeout_sec: u64, cache_cap_mb: u64) !c.pid_t {
    const self_z = zutil.readLink(allocator, "/proc/self/exe") catch try allocator.dupeSentinel(u8, "md-archive", 0);
    defer allocator.free(self_z);
    const arch_z = try allocator.dupeSentinel(u8, archive_real, 0);
    defer allocator.free(arch_z);

    var timeout_buf: [32]u8 = undefined;
    const timeout_s = std.fmt.bufPrintSentinel(&timeout_buf, "{d}", .{idle_timeout_sec}, 0) catch unreachable;
    var cache_buf: [32]u8 = undefined;
    const cache_s = std.fmt.bufPrintSentinel(&cache_buf, "{d}", .{cache_cap_mb}, 0) catch unreachable;

    const pid = c.fork();
    if (pid < 0) return error.ForkFailed;
    if (pid == 0) {
        _ = c.setsid();
        detachStdio();
        var argv = [_:null]?[*:0]const u8{
            self_z.ptr,
            "mount",
            "--foreground",
            "--idle-timeout",
            timeout_s.ptr,
            "--cache-cap-mb",
            cache_s.ptr,
            arch_z.ptr,
        };
        _ = c.execv(self_z.ptr, @ptrCast(&argv));
        c._exit(127);
    }
    return pid;
}

/// Waits up to 15 seconds for the daemon's mount, or until the daemon exits.
pub fn waitUntilReady(allocator: Alloc, mountpoint: []const u8, daemon_pid: c.pid_t) bool {
    const deadline = sync.monotonicMs() + 15000;
    while (sync.monotonicMs() < deadline) {
        if (fuse_mount.checkMountStatus(allocator, mountpoint) == .mounted_alive) return true;
        if (c.waitpid(daemon_pid, null, c.WNOHANG) == daemon_pid) break;
        _ = c.usleep(50 * 1000);
    }
    return fuse_mount.checkMountStatus(allocator, mountpoint) == .mounted_alive;
}

/// In a forked child: points stdin/stdout/stderr at /dev/null.
pub fn detachStdio() void {
    const devnull = c.open("/dev/null", c.O_RDWR);
    if (devnull < 0) return;
    _ = c.dup2(devnull, c.STDIN_FILENO);
    _ = c.dup2(devnull, c.STDOUT_FILENO);
    _ = c.dup2(devnull, c.STDERR_FILENO);
    if (devnull > 2) _ = c.close(devnull);
}

/// Mounts the archive and serves it until it is unmounted or idle.
fn serve(allocator: Alloc, archive_real: []const u8, mountpoint: []const u8, idle_timeout_sec: u64, cache_cap_mb: u64) !u8 {
    var pw: cli.Password = .{ .allocator = allocator, .archive_path = archive_real };
    defer pw.deinit();
    var archive = openArchive(&pw) orelse return 1;
    defer archive.deinit();

    const cache_dir = fuse_mount.defaultCacheDir(allocator, mountpoint) catch {
        cli.stderrPrint("md-archive: failed to compute cache dir\n", .{});
        return 1;
    };
    defer allocator.free(cache_dir);

    var server = fuse_fs.FuseServer.init(allocator, &archive, mountpoint, cache_dir, pw.value, .{
        .idle_timeout_sec = idle_timeout_sec,
        .cache_cap = cache_cap_mb * 1024 * 1024,
    }) catch |err| {
        cli.stderrPrint("md-archive: failed to initialize FUSE server: {s}\n", .{@errorName(err)});
        return 1;
    };
    defer server.deinit();

    server.mount(zutil.basename(archive_real)) catch |err| {
        cli.stderrPrint("md-archive: FUSE mount failed: {s}\n", .{@errorName(err)});
        dialog.showError(allocator, "md-archive", "Failed to mount archive (is FUSE available? is fusermount3 installed?)");
        return 1;
    };
    server.serve();

    // Unmount if still mounted; server.deinit removes the cache.
    if (fuse_mount.checkMountStatus(allocator, mountpoint) != .not_mounted) {
        fuse_mount.unmount(allocator, mountpoint, true) catch {};
    }
    const mp_z = allocator.dupeSentinel(u8, mountpoint, 0) catch return 0;
    defer allocator.free(mp_z);
    _ = c.rmdir(mp_z.ptr); // only if empty
    return 0;
}

/// Opens the archive without a password first, so only encrypted headers ask for one
/// up front; encrypted files ask when they are read. Reports its own errors.
fn openArchive(pw: *cli.Password) ?sz.Archive {
    const allocator = pw.allocator;
    const name = zutil.basename(pw.archive_path);
    const prov = pw.provider();
    var err_buf: [512]u8 = undefined;

    for (0..5) |attempt| {
        return sz.Archive.open(allocator, pw.archive_path, if (pw.value != null) &prov else null, &err_buf) catch |err| {
            if (err != error.WrongPassword) {
                const msg = std.mem.sliceTo(&err_buf, 0);
                cli.stderrPrint("md-archive: cannot open archive: {s} ({s})\n", .{ msg, @errorName(err) });
                dialog.showError(allocator, "md-archive", if (msg.len > 0) msg else "Failed to open archive");
                return null;
            }
            const title = (if (attempt == 0)
                std.fmt.allocPrint(allocator, "Password for {s}", .{name})
            else
                std.fmt.allocPrint(allocator, "Wrong password — retry for {s}", .{name})) catch return null;
            defer allocator.free(title);
            pw.set(cli.promptPassword(allocator, title) catch return null);
            continue;
        };
    }
    dialog.showError(allocator, "md-archive", "Too many wrong password attempts");
    return null;
}
