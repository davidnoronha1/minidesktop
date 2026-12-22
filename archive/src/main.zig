const std = @import("std");
const zutil = @import("zutil.zig");
const sz = @import("sevenzip.zig");
const dialog = @import("dialog.zig");
const volume = @import("volume.zig");
const safety = @import("safety.zig");
const fuse_mount = @import("fuse_mount.zig");
const fuse_fs = @import("fuse_fs.zig");
const cache_mod = @import("cache.zig");
const sync = @import("sync.zig");

const c = @import("c");

const Alloc = std.mem.Allocator;

fn stderrPrint(comptime fmt: []const u8, args: anytype) void {
    var buf: [4096]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, fmt, args) catch return;
    _ = c.write(c.STDERR_FILENO, msg.ptr, msg.len);
}

fn stdoutPrint(comptime fmt: []const u8, args: anytype) void {
    var buf: [8192]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, fmt, args) catch return;
    var written: usize = 0;
    while (written < msg.len) {
        const n = c.write(c.STDOUT_FILENO, msg.ptr + written, msg.len - written);
        if (n <= 0) break;
        written += @intCast(n);
    }
}

fn usage() void {
    const text =
        \\md-archive - mount and extract archives (7-Zip backend, FUSE mount)
        \\
        \\Usage:
        \\  md-archive open <archive>...
        \\  md-archive mount [--foreground] [--idle-timeout SEC] <archive>
        \\  md-archive umount <archive-or-mountpoint>...
        \\  md-archive list <archive>
        \\  md-archive extract [--here|--to [DIR]] [--folder DIR] <archive>...
        \\  md-archive create [--folder DIR] [--] <files...>
        \\
        \\Options:
        \\  --help, -h       Show this help
        \\  --version        Show version
        \\
    ;
    _ = c.write(c.STDERR_FILENO, text, text.len);
}

fn realpathAlloc(allocator: Alloc, path: []const u8) ![]u8 {
    return fuse_mount.realpathAlloc(allocator, path);
}

fn isDir(path_z: [:0]const u8) bool {
    var st: c.struct_stat = undefined;
    if (c.stat(path_z.ptr, &st) != 0) return false;
    return c.S_ISDIR(st.st_mode);
}

fn fileExistsZ(path_z: [:0]const u8) bool {
    return c.access(path_z.ptr, c.F_OK) == 0;
}

fn mkdirP(path: []const u8) !void {
    var buf: [4096]u8 = undefined;
    if (path.len >= buf.len) return error.PathTooLong;
    @memcpy(buf[0..path.len], path);
    buf[path.len] = 0;
    var i: usize = 1;
    while (i <= path.len) : (i += 1) {
        if (i == path.len or buf[i] == '/') {
            const saved = buf[i];
            buf[i] = 0;
            if (c.mkdir(&buf, 0o755) != 0 and std.c._errno().* != c.EEXIST) return error.IoError;
            buf[i] = saved;
        }
    }
}

fn basename(path: []const u8) []const u8 {
    return if (std.mem.lastIndexOfScalar(u8, path, '/')) |i| path[i + 1 ..] else path;
}

fn dirname(path: []const u8) []const u8 {
    if (std.mem.lastIndexOfScalar(u8, path, '/')) |i| {
        if (i == 0) return "/";
        return path[0..i];
    }
    return ".";
}

fn archiveRealPath(allocator: Alloc, path: []const u8) ![]u8 {
    // Resolve non-first volume to first volume for opening
    const first = try volume.resolveFirstVolume(allocator, path);
    defer allocator.free(first);
    return realpathAlloc(allocator, first);
}

fn ensureNotMissingVolume(allocator: Alloc, path: []const u8, no_dialog: bool) !void {
    if (try volume.missingFirstVolumeName(allocator, path)) |missing| {
        defer allocator.free(missing);
        var buf: [1024]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "Missing volume: {s}\nOpen the first volume of the archive instead.", .{missing}) catch "Missing archive volume";
        if (no_dialog) {
            stderrPrint("md-archive error: {s}\n", .{msg});
        } else {
            dialog.showError(allocator, "md-archive", msg);
        }
        return error.MissingVolume;
    }
    if (try volume.checkSplitGap(allocator, path)) |missing| {
        defer allocator.free(missing);
        var buf: [1024]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "Missing volume: {s}", .{missing}) catch "Missing archive volume";
        if (no_dialog) {
            stderrPrint("md-archive error: {s}\n", .{msg});
        } else {
            dialog.showError(allocator, "md-archive", msg);
        }
        return error.MissingVolume;
    }
}

fn askPasswordOnce(allocator: Alloc, archive_path: []const u8) ?[]u8 {
    var out: [1024]u8 = undefined;
    @memset(&out, 0);
    const title_buf = std.fmt.allocPrint(allocator, "Password for {s}", .{basename(archive_path)}) catch return null;
    defer allocator.free(title_buf);
    const status = dialog.askPassword(allocator, title_buf, &out);
    if (status != .provided) return null;
    const len = std.mem.indexOfScalar(u8, &out, 0) orelse 0;
    if (len == 0) return null;
    return allocator.dupe(u8, out[0..len]) catch null;
}

const MountInfo = struct {
    mountpoint: []u8,
    archive_real: []u8,
};

fn computeMountpoint(allocator: Alloc, archive_real: []const u8) ![]u8 {
    return fuse_mount.defaultMountpoint(allocator, archive_real);
}

fn mountIsOurs(allocator: Alloc, mountpoint: []const u8, archive_real: []const u8) bool {
    // We consider it "ours" if mounted and the mountpoint matches our deterministic scheme.
    const mp = computeMountpoint(allocator, archive_real) catch return false;
    defer allocator.free(mp);
    return std.mem.eql(u8, mp, mountpoint);
}

fn launchThunar(allocator: Alloc, mountpoint: []const u8) void {
    const mp_z = zutil.dupeZ(allocator, mountpoint) catch return;
    defer allocator.free(mp_z);
    const pid = c.fork();
    if (pid < 0) return;
    if (pid == 0) {
        _ = c.setsid();
        const pid2 = c.fork();
        if (pid2 < 0) c._exit(127);
        if (pid2 > 0) c._exit(0);
        // Detach stdio in grandchild so caller never blocks on Thunar
        const devnull = c.open("/dev/null", c.O_RDWR);
        if (devnull >= 0) {
            _ = c.dup2(devnull, c.STDIN_FILENO);
            _ = c.dup2(devnull, c.STDOUT_FILENO);
            _ = c.dup2(devnull, c.STDERR_FILENO);
            if (devnull > 2) _ = c.close(devnull);
        }
        var argv = [_:null]?[*:0]const u8{ "thunar", mp_z.ptr, null };
        _ = c.execvp("thunar", @ptrCast(&argv));
        // Fallback: xdg-open
        var argv2 = [_:null]?[*:0]const u8{ "xdg-open", mp_z.ptr, null };
        _ = c.execvp("xdg-open", @ptrCast(&argv2));
        c._exit(127);
    }
    _ = c.waitpid(pid, null, 0);
}

fn getSelfExe(allocator: Alloc) ![]u8 {
    var buf: [4096]u8 = undefined;
    const n = c.readlink("/proc/self/exe", &buf, buf.len);
    if (n < 0) return error.SelfExeFailed;
    return allocator.dupe(u8, buf[0..@intCast(n)]);
}

fn spawnMountDaemon(allocator: Alloc, archive_real: []const u8, idle_timeout_sec: u64, cache_cap_mb: u64) !c.pid_t {
    // Re-exec self as: md-archive mount --foreground --idle-timeout N --cache-cap-mb M <archive>
    const self_exe = getSelfExe(allocator) catch try allocator.dupe(u8, "md-archive");
    defer allocator.free(self_exe);

    const self_z = try zutil.dupeZ(allocator, self_exe);
    defer allocator.free(self_z);
    const arch_z = try zutil.dupeZ(allocator, archive_real);
    defer allocator.free(arch_z);

    var timeout_buf: [32]u8 = undefined;
    const timeout_s = std.fmt.bufPrintSentinel(&timeout_buf, "{d}", .{idle_timeout_sec}, 0) catch "300";
    var cache_buf: [32]u8 = undefined;
    const cache_s = std.fmt.bufPrintSentinel(&cache_buf, "{d}", .{cache_cap_mb}, 0) catch "512";

    const pid = c.fork();
    if (pid < 0) return error.ForkFailed;
    if (pid == 0) {
        // New session so we don't die with caller
        _ = c.setsid();
        const devnull = c.open("/dev/null", c.O_RDWR);
        if (devnull >= 0) {
            _ = c.dup2(devnull, c.STDIN_FILENO);
            _ = c.dup2(devnull, c.STDOUT_FILENO);
            _ = c.dup2(devnull, c.STDERR_FILENO);
            if (devnull > 2) _ = c.close(devnull);
        }
        var argv = [_:null]?[*:0]const u8{
            self_z.ptr,
            "mount",
            "--foreground",
            "--idle-timeout",
            timeout_s.ptr,
            "--cache-cap-mb",
            cache_s.ptr,
            arch_z.ptr,
            null,
        };
        _ = c.execv(self_z.ptr, @ptrCast(&argv));
        c._exit(127);
    }
    return pid;
}

fn waitForMount(allocator: Alloc, mountpoint: []const u8, daemon_pid: c.pid_t, timeout_ms: i64) bool {
    const deadline = sync.monotonicMs() + timeout_ms;
    while (sync.monotonicMs() < deadline) {
        const st = fuse_mount.checkMountStatus(allocator, mountpoint);
        if (st == .mounted_alive) return true;
        if (daemon_pid > 0) {
            var wstatus: c_int = 0;
            const wr = c.waitpid(daemon_pid, &wstatus, c.WNOHANG);
            if (wr == daemon_pid) {
                return fuse_mount.checkMountStatus(allocator, mountpoint) == .mounted_alive;
            }
        }
        _ = c.usleep(50 * 1000);
    }
    return fuse_mount.checkMountStatus(allocator, mountpoint) == .mounted_alive;
}

fn cmdMount(allocator: Alloc, args: []const []const u8) !u8 {
    var foreground = false;
    var idle_timeout_sec: u64 = 300; // default 5 minutes
    var cache_cap_mb: u64 = safety.Limits.default_cache_cap / (1024 * 1024);
    var archive_path: ?[]const u8 = null;

    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (std.mem.eql(u8, a, "--foreground")) {
            foreground = true;
        } else if (std.mem.eql(u8, a, "--idle-timeout")) {
            i += 1;
            if (i >= args.len) return error.InvalidArg;
            idle_timeout_sec = std.fmt.parseInt(u64, args[i], 10) catch 300;
        } else if (std.mem.eql(u8, a, "--cache-cap-mb")) {
            i += 1;
            if (i >= args.len) return error.InvalidArg;
            const mb = std.fmt.parseInt(u64, args[i], 10) catch 512;
            cache_cap_mb = @max(@as(u64, 1), mb);
        } else if (a.len > 0 and a[0] == '-') {
            stderrPrint("md-archive mount: unknown option: {s}\n", .{a});
            return 2;
        } else {
            archive_path = a;
        }
    }

    const ap = archive_path orelse {
        stderrPrint("md-archive mount: missing archive path\n", .{});
        return 2;
    };

    try ensureNotMissingVolume(allocator, ap, false);

    const archive_real = archiveRealPath(allocator, ap) catch |err| {
        stderrPrint("md-archive: cannot resolve path '{s}': {s}\n", .{ ap, @errorName(err) });
        return 1;
    };
    defer allocator.free(archive_real);

    const mountpoint = computeMountpoint(allocator, archive_real) catch {
        stderrPrint("md-archive: failed to compute mountpoint\n", .{});
        return 1;
    };
    defer allocator.free(mountpoint);

    // Reuse existing alive mount
    const mp_status = fuse_mount.prepareMountpoint(allocator, mountpoint) catch |err| {
        stderrPrint("md-archive: cannot prepare mountpoint '{s}': {s}\n", .{ mountpoint, @errorName(err) });
        return 1;
    };
    if (mp_status == .mounted_alive) {
        // Already mounted; print mountpoint and exit.
        stdoutPrint("{s}\n", .{mountpoint});
        return 0;
    }

    // If not foreground, daemonize self and return (parent of daemon prints mountpoint after ready)
    if (!foreground) {
        const daemon_pid = spawnMountDaemon(allocator, archive_real, idle_timeout_sec, cache_cap_mb) catch {
            stderrPrint("md-archive: failed to start mount daemon\n", .{});
            return 1;
        };
        if (waitForMount(allocator, mountpoint, daemon_pid, 15000)) {
            stdoutPrint("{s}\n", .{mountpoint});
            return 0;
        }
        stderrPrint("md-archive: mount did not become ready: {s}\n", .{mountpoint});
        return 1;
    }

    // Foreground: open archive and serve
    var err_buf: [512]u8 = undefined;

    // For header-encrypted archives, ask password once up front (retrying on wrong password).
    var password: ?[]u8 = null;
    defer if (password) |p| {
        std.crypto.secureZero(u8, p);
        allocator.free(p);
    };

    var archive: sz.Archive = undefined;
    var opened = false;
    var attempt: usize = 0;
    while (attempt < 5) : (attempt += 1) {
        var pw_ctx = struct {
            pw: ?[]const u8,
            pub fn f(ctx: ?*anyopaque, out_buf: []u8) sz.PasswordStatus {
                const self: *@This() = @ptrCast(@alignCast(ctx.?));
                const p = self.pw orelse return .unavailable;
                const n = @min(p.len, out_buf.len -| 1);
                @memcpy(out_buf[0..n], p[0..n]);
                out_buf[n] = 0;
                return .provided;
            }
        }{ .pw = password };
        const pw_prov = sz.PasswordProvider{ .ctx = @ptrCast(&pw_ctx), .func = @TypeOf(pw_ctx).f };
        const prov_ptr: ?*const sz.PasswordProvider = if (password != null) &pw_prov else null;

        if (sz.Archive.open(allocator, archive_real, null, prov_ptr, &err_buf)) |a| {
            archive = a;
            opened = true;
            break;
        } else |err| {
            if (err == error.WrongPassword) {
                if (password) |old| {
                    std.crypto.secureZero(u8, old);
                    allocator.free(old);
                    password = null;
                }
                const title = if (attempt == 0)
                    std.fmt.allocPrint(allocator, "Password for {s}", .{basename(archive_real)}) catch null
                else
                    std.fmt.allocPrint(allocator, "Wrong password — retry for {s}", .{basename(archive_real)}) catch null;
                defer if (title) |t| allocator.free(t);
                var pw_buf: [1024]u8 = undefined;
                defer std.crypto.secureZero(u8, &pw_buf);
                const status = dialog.askPassword(allocator, title orelse "Archive password", &pw_buf);
                if (status != .provided) {
                    return 1; // cancelled or no dialog
                }
                const plen = std.mem.indexOfScalar(u8, &pw_buf, 0) orelse 0;
                if (plen == 0) return 1;
                password = try allocator.dupe(u8, pw_buf[0..plen]);
                continue;
            }
            const msg = std.mem.sliceTo(&err_buf, 0);
            stderrPrint("md-archive: cannot open archive: {s} ({s})\n", .{ msg, @errorName(err) });
            dialog.showError(allocator, "md-archive", if (msg.len > 0) msg else "Failed to open archive");
            return 1;
        }
    }
    if (!opened) {
        dialog.showError(allocator, "md-archive", "Too many wrong password attempts");
        return 1;
    }
    defer archive.deinit();

    const cache_dir = fuse_mount.defaultCacheDir(allocator, mountpoint) catch {
        stderrPrint("md-archive: failed to compute cache dir\n", .{});
        return 1;
    };
    defer allocator.free(cache_dir);

    const fsname = basename(archive_real);
    const fuse_fd = fuse_mount.mountFuse(allocator, mountpoint, fsname) catch |err| {
        stderrPrint("md-archive: FUSE mount failed: {s}\n", .{@errorName(err)});
        dialog.showError(allocator, "md-archive", "Failed to mount archive (is FUSE available? is fusermount3 installed?)");
        return 1;
    };

    var server = fuse_fs.FuseServer.init(
        allocator,
        &archive,
        fuse_fd,
        mountpoint,
        cache_dir,
        password,
        .{
            .idle_timeout_sec = idle_timeout_sec,
            .num_workers = 8,
            .cache_cap = cache_cap_mb * 1024 * 1024,
            .allow_dialog = true,
        },
    ) catch |err| {
        stderrPrint("md-archive: failed to initialize FUSE server: {s}\n", .{@errorName(err)});
        _ = c.close(fuse_fd);
        fuse_mount.unmount(allocator, mountpoint, true) catch {};
        return 1;
    };
    defer server.deinit();

    // Serve until unmounted / idle / destroyed
    server.serve();

    // Cleanup: unmount if still mounted, remove cache
    const st = fuse_mount.checkMountStatus(allocator, mountpoint);
    if (st == .mounted_stale) {
        fuse_mount.unmount(allocator, mountpoint, true) catch {};
    } else if (st == .mounted_alive) {
        fuse_mount.unmount(allocator, mountpoint, true) catch {};
    }

    // Best-effort cleanup of cache dir contents and dir
    cleanupCacheDir(cache_dir);

    // Try to remove mountpoint dir (only if empty)
    const mp_z = zutil.dupeZ(allocator, mountpoint) catch return 0;
    defer allocator.free(mp_z);
    _ = c.rmdir(mp_z.ptr);

    return 0;
}

fn cleanupCacheDir(cache_dir: []const u8) void {
    var buf: [4096]u8 = undefined;
    if (cache_dir.len + 32 >= buf.len) return;
    // remove files inside
    const dir_z = std.fmt.bufPrintSentinel(&buf, "{s}", .{cache_dir}, 0) catch return;
    const dir = c.opendir(dir_z.ptr) orelse return;
    defer _ = c.closedir(dir);
    while (c.readdir(dir)) |ent| {
        const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&ent.*.d_name)), 0);
        if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) continue;
        var fbuf: [4352]u8 = undefined;
        const fp = std.fmt.bufPrintSentinel(&fbuf, "{s}/{s}", .{ cache_dir, name }, 0) catch continue;
        _ = c.unlink(fp.ptr);
    }
    _ = c.rmdir(dir_z.ptr);
}

// ---------------- Password provider for CLI operations ----------------

const CliPwState = struct {
    allocator: Alloc,
    archive_path: []const u8,
    password: ?[]u8 = null,
    failed_once: bool = false,
    locked: bool = false,
};

const CliPwCtx = struct {
    state: *CliPwState,
    password: ?[*:0]const u8,
};

fn cliPasswordThunk(ctx: ?*anyopaque, out_buf: []u8) sz.PasswordStatus {
    if (ctx == null) return .unavailable;
    const cc: *CliPwCtx = @ptrCast(@alignCast(ctx.?));
    if (cc.password) |pw| {
        const s = std.mem.span(pw);
        const n = @min(s.len, out_buf.len -| 1);
        @memcpy(out_buf[0..n], s[0..n]);
        out_buf[n] = 0;
        return .provided;
    }
    const st = cc.state;
    if (st.password != null and !st.failed_once) {
        const pw = st.password.?;
        const n = @min(pw.len, out_buf.len -| 1);
        @memcpy(out_buf[0..n], pw[0..n]);
        out_buf[n] = 0;
        return .provided;
    }
    if (st.locked) return .cancelled;
    st.locked = true;
    defer st.locked = false;
    var tmp: [1024]u8 = undefined;
    defer std.crypto.secureZero(u8, &tmp);
    @memset(&tmp, 0);
    const title = if (st.failed_once)
        std.fmt.allocPrint(st.allocator, "Wrong password — retry for {s}", .{basename(st.archive_path)}) catch return .unavailable
    else
        std.fmt.allocPrint(st.allocator, "{s} needs a password", .{basename(st.archive_path)}) catch return .unavailable;
    defer st.allocator.free(title);
    const status = dialog.askPassword(st.allocator, title, &tmp);
    if (status != .provided) return status;
    const len = std.mem.indexOfScalar(u8, &tmp, 0) orelse 0;
    if (len == 0) return .cancelled;
    if (st.password) |old| {
        std.crypto.secureZero(u8, old);
        st.allocator.free(old);
        st.password = null;
    }
    st.password = st.allocator.dupe(u8, tmp[0..len]) catch return .unavailable;
    st.failed_once = false;
    const n = @min(st.password.?.len, out_buf.len -| 1);
    @memcpy(out_buf[0..n], st.password.?[0..n]);
    out_buf[n] = 0;
    return .provided;
}

const OpenCtx = struct {
    allocator: Alloc,
    archive_path: []const u8,
    pw_state: CliPwState,
};

fn openArchiveCli(ctx: *OpenCtx, path: []const u8, err_buf: []u8) !sz.Archive {
    var pw_ctx = CliPwCtx{ .state = &ctx.pw_state, .password = null };
    const prov = sz.PasswordProvider{ .ctx = &pw_ctx, .func = cliPasswordThunk };
    var attempt: usize = 0;
    while (attempt < 5) : (attempt += 1) {
        if (sz.Archive.open(ctx.allocator, path, null, &prov, err_buf)) |arc| {
            return arc;
        } else |err| {
            if (err == error.WrongPassword and attempt + 1 < 5) {
                ctx.pw_state.failed_once = true;
                continue;
            }
            return err;
        }
    }
    return error.WrongPassword;
}

// ---------------- list ----------------

fn cmdList(allocator: Alloc, args: []const []const u8) !u8 {
    if (args.len == 0) {
        stderrPrint("md-archive list: archive path required\n", .{});
        return 1;
    }
    const path = args[0];
    var oerr: [512]u8 = undefined;
    if (archiveRealPath(allocator, path)) |rp| {
        defer allocator.free(rp);
        var ctx = OpenCtx{ .allocator = allocator, .archive_path = rp, .pw_state = .{ .allocator = allocator, .archive_path = rp } };
        defer if (ctx.pw_state.password) |pw| { std.crypto.secureZero(u8, pw); allocator.free(pw); };
        var arc = openArchiveCli(&ctx, rp, &oerr) catch |e| {
            stderrPrint("md-archive list: {s}: {s}\n", .{ path, friendlyError(e, &oerr) });
            return 1;
        };
        defer arc.deinit();
        listEntries(&arc);
        return 0;
    } else |e| {
        stderrPrint("md-archive list: {s}: {s}\n", .{ path, friendlyError(e, &oerr) });
        return 1;
    }
}

fn friendlyError(e: anyerror, detail: []const u8) []const u8 {
    return switch (e) {
        error.MissingVolume => "missing archive volume (first volume not found)",
        error.WrongPassword => "wrong password or encrypted headers",
        error.Cancelled => "cancelled",
        error.FileNotFound => "file not found",
        error.IoError => if (detail.len > 0 and !std.mem.eql(u8, detail, "unrecognized or invalid archive format")) detail else "I/O error",
        error.NotArchive => "not a recognized archive",
        error.OpenFailed => if (detail.len > 0) detail else "failed to open archive",
        error.Unsupported => if (detail.len > 0) detail else "unsupported archive",
        else => if (detail.len > 0) detail else @errorName(e),
    };
}

fn listEntries(arc: *const sz.Archive) void {
    var total: u64 = 0;
    var count: u64 = 0;
    for (arc.entries()) |e| {
        if (e.unsafe_path) continue;
        count += 1;
        total += e.size;
        const kind: []const u8 = if (e.is_dir) "d" else if (e.is_symlink) "l" else "-";
        const enc: []const u8 = if (e.is_encrypted) " encrypted" else "";
        const sol: []const u8 = if (e.is_solid) " solid" else "";
        stdoutPrint("{s} {d:>12} {s}{s}{s}\n", .{ kind, e.size, e.path, enc, sol });
    }
    stdoutPrint("{d} entries, {d} bytes\n", .{ count, total });
}

fn listEntriesToBuf(arc: *const sz.Archive, out: *std.ArrayList(u8), allocator: Alloc) !void {
    // unused helper stub kept minimal
    _ = arc;
    _ = out;
    _ = allocator;
}

// ---------------- open ----------------

fn cmdOpen(allocator: Alloc, args: []const []const u8) !u8 {
    var idle_timeout_sec: u64 = 300;
    var paths: std.ArrayList([]const u8) = .empty;
    defer paths.deinit(allocator);

    var i: usize = 0;
    var end_opts = false;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (!end_opts and std.mem.eql(u8, a, "--")) {
            end_opts = true;
        } else if (!end_opts and std.mem.eql(u8, a, "--idle-timeout")) {
            i += 1;
            if (i >= args.len) return 2;
            idle_timeout_sec = std.fmt.parseInt(u64, args[i], 10) catch 300;
        } else if (!end_opts and a.len > 0 and a[0] == '-') {
            stderrPrint("md-archive open: unknown option: {s}\n", .{a});
            return 2;
        } else {
            try paths.append(allocator, a);
        }
    }
    if (paths.items.len == 0) {
        stderrPrint("md-archive open: at least one archive is required\n", .{});
        return 2;
    }

    const dedup = volume.deduplicateSelection(allocator, paths.items) catch |e| {
        stderrPrint("md-archive open: {s}\n", .{@errorName(e)});
        return 1;
    };
    defer {
        for (dedup) |p| allocator.free(p);
        allocator.free(dedup);
    }

    var rc: u8 = 0;
    for (dedup) |p| {
        ensureNotMissingVolume(allocator, p, false) catch {
            rc = 1;
            continue;
        };
        const archive_real = archiveRealPath(allocator, p) catch |e| {
            stderrPrint("md-archive open: {s}: {s}\n", .{ p, @errorName(e) });
            const msg = std.fmt.allocPrint(allocator, "Cannot open {s}: {s}", .{ p, @errorName(e) }) catch null;
            defer if (msg) |m| allocator.free(m);
            dialog.showError(allocator, "md-archive", msg orelse "Cannot open archive");
            rc = 1;
            continue;
        };
        defer allocator.free(archive_real);

        const mountpoint = computeMountpoint(allocator, archive_real) catch {
            rc = 1;
            continue;
        };
        defer allocator.free(mountpoint);

        const mp_status = fuse_mount.prepareMountpoint(allocator, mountpoint) catch |e| {
            stderrPrint("md-archive open: mountpoint failed: {s}\n", .{@errorName(e)});
            rc = 1;
            continue;
        };
        if (mp_status != .mounted_alive) {
            const daemon_pid = spawnMountDaemon(allocator, archive_real, idle_timeout_sec, safety.Limits.default_cache_cap / (1024 * 1024)) catch {
                stderrPrint("md-archive open: failed to start mount daemon\n", .{});
                rc = 1;
                continue;
            };
            if (!waitForMount(allocator, mountpoint, daemon_pid, 15000)) {
                stderrPrint("md-archive open: mount did not become ready ({s})\n", .{mountpoint});
                const msg = std.fmt.allocPrint(allocator, "Failed to mount {s}\n(is fusermount3 installed?)", .{basename(p)}) catch null;
                defer if (msg) |m| allocator.free(m);
                dialog.showError(allocator, "md-archive", msg orelse "Failed to mount archive");
                rc = 1;
                continue;
            }
        }
        launchThunar(allocator, mountpoint);
    }
    return rc;
}

// ---------------- umount ----------------

fn cmdUmount(allocator: Alloc, args: []const []const u8) !u8 {
    if (args.len == 0) {
        stderrPrint("md-archive umount: path required\n", .{});
        return 2;
    }
    var rc: u8 = 0;
    for (args) |arg| {
        if (arg.len == 0 or arg[0] == '-') continue;
        const arg_z = zutil.dupeZ(allocator, arg) catch continue;
        defer allocator.free(arg_z);

        var target_mp: ?[]u8 = null;
        defer if (target_mp) |mp| allocator.free(mp);

        if (isDir(arg_z)) {
            if (fuse_mount.checkMountStatus(allocator, arg) != .not_mounted) {
                target_mp = allocator.dupe(u8, arg) catch null;
            } else if (realpathAlloc(allocator, arg)) |rp| {
                defer allocator.free(rp);
                target_mp = computeMountpoint(allocator, rp) catch null;
            } else |_| {}
        } else {
            if (volume.resolveFirstVolume(allocator, arg)) |first| {
                defer allocator.free(first);
                if (realpathAlloc(allocator, first)) |rp| {
                    defer allocator.free(rp);
                    target_mp = computeMountpoint(allocator, rp) catch null;
                } else |_| {
                    target_mp = computeMountpoint(allocator, arg) catch null;
                }
            } else |_| {
                target_mp = computeMountpoint(allocator, arg) catch null;
            }
        }
        const mp = target_mp orelse {
            rc = 1;
            continue;
        };
        const st = fuse_mount.checkMountStatus(allocator, mp);
        if (st == .not_mounted) {
            stderrPrint("md-archive umount: not mounted: {s}\n", .{mp});
            rc = 1;
            continue;
        }
        fuse_mount.unmount(allocator, mp, false) catch {
            fuse_mount.unmount(allocator, mp, true) catch {
                stderrPrint("md-archive umount: failed to unmount {s}\n", .{mp});
                rc = 1;
                continue;
            };
        };
        // Give the daemon a moment to exit, then remove the directory if empty.
        var tries: usize = 0;
        while (tries < 20) : (tries += 1) {
            _ = c.usleep(50 * 1000);
            const mp_z = zutil.dupeZ(allocator, mp) catch break;
            defer allocator.free(mp_z);
            if (fuse_mount.checkMountStatus(allocator, mp) == .not_mounted) {
                _ = c.rmdir(mp_z.ptr);
                break;
            }
        }
    }
    return rc;
}

// ---------------- extract ----------------

const ExtractSink = struct {
    allocator: Alloc,
    root_fd: i32,
    entries: []const sz.Entry,
    dest_paths: [](?[]u8), // per entry index, null if skipped
    open_fds: std.AutoHashMap(u32, i32),
    current_idx: ?u32 = null,
    current_fd: i32 = -1,
    failed: bool = false,
    err_msg: ?[]const u8 = null,
    bytes_written: u64 = 0,
    total_bytes: u64 = 0,
    progress: ?*dialog.Progress = null,
    cancel_flag: ?*volatile i32 = null,

    fn deinit(self: *ExtractSink) void {
        var it = self.open_fds.valueIterator();
        while (it.next()) |fd| {
            if (fd.* >= 0) _ = c.close(fd.*);
        }
        self.open_fds.deinit();
    }

    fn closeCurrent(self: *ExtractSink) void {
        if (self.current_fd >= 0) {
            _ = c.close(self.current_fd);
            self.current_fd = -1;
        }
        if (self.current_idx) |idx| {
            _ = self.open_fds.remove(idx);
        }
        self.current_idx = null;
    }

    fn fail(self: *ExtractSink, msg: []const u8) bool {
        if (!self.failed) {
            self.failed = true;
            self.err_msg = msg;
        }
        return false;
    }

    fn onData(ctx: ?*anyopaque, index: u32, data: []const u8) bool {
        const self: *ExtractSink = @ptrCast(@alignCast(ctx.?));
        if (self.failed) return false;
        if (index >= self.entries.len) return true;
        const entry = &self.entries[index];
        if (entry.is_dir or entry.is_symlink) return true;
        const rel = self.dest_paths[index] orelse return true;

        if (self.current_idx != index or self.current_fd < 0) {
            self.closeCurrent();
            const fd = safety.openFileBeneathNoFollow(self.allocator, self.root_fd, rel, true, 0o644) catch |e| {
                self.failed = true;
                self.err_msg = switch (e) {
                    error.UnsafePath => "unsafe path during extraction",
                    error.IsDir => "entry collides with directory",
                    error.AccessDenied => "permission denied",
                    else => "failed to create file",
                };
                return false;
            };
            self.current_fd = fd;
            self.current_idx = index;
            self.open_fds.put(index, fd) catch {};
        }

        var off: usize = 0;
        while (off < data.len) {
            const n = c.write(self.current_fd, data.ptr + off, data.len - off);
            if (n < 0) {
                if (std.c._errno().* == c.EINTR) continue;
                return self.fail("write failed");
            }
            if (n == 0) return self.fail("write failed");
            off += @intCast(n);
        }
        self.bytes_written += data.len;
        if (self.progress) |p| {
            if (self.total_bytes > 0) {
                const pct: u32 = @intCast(@min(@as(u64, 99), (self.bytes_written * 100) / self.total_bytes));
                p.setPercent(pct);
            }
            if (self.cancel_flag) |cf| {
                if (p.pollCancelled()) cf.* = 1;
            }
        }
        return true;
    }

    fn onDone(ctx: ?*anyopaque, index: u32, op_res: i32) bool {
        const self: *ExtractSink = @ptrCast(@alignCast(ctx.?));
        const had_stream = self.current_idx == index;
        if (had_stream) {
            self.closeCurrent();
        }
        if (op_res != sz.c.MD7Z_OP_OK) {
            if (op_res == sz.c.MD7Z_OP_WRONG_PASSWORD) {
                self.failed = true;
                self.err_msg = "wrong password";
            } else if (!self.failed) {
                self.failed = true;
                self.err_msg = "extraction failed (corrupt or unsupported data)";
            }
            return false;
        }
        if (self.failed) return false;
        if (index >= self.entries.len) return true;
        const entry = &self.entries[index];
        if (entry.is_dir or entry.is_symlink) return true;
        // Ensure zero-length files exist.
        if (!had_stream) {
            if (self.dest_paths[index]) |rel| {
                const fd = safety.openFileBeneathNoFollow(self.allocator, self.root_fd, rel, true, 0o644) catch {
                    self.failed = true;
                    self.err_msg = "failed to create file";
                    return false;
                };
                _ = c.fchmod(fd, 0o644);
                _ = c.close(fd);
            }
        }
        return true;
    }
};

fn nonClashName(allocator: Alloc, dir_fd: i32, dir_path: []const u8, name: []const u8, is_dir: bool) ![]u8 {
    var buf: [512]u8 = undefined;
    var i: u32 = 0;
    while (i < 10000) : (i += 1) {
        const cand = if (i == 0)
            try allocator.dupe(u8, name)
        else
            try std.fmt.allocPrint(allocator, "{s}.{d}", .{ name, i });
        if (cand.len >= buf.len) {
            allocator.free(cand);
            return error.PathTooLong;
        }
        @memcpy(buf[0..cand.len], cand);
        buf[cand.len] = 0;
        const exists = blk: {
            var st: c.struct_stat = undefined;
            const rc = c.fstatat(dir_fd, @ptrCast(&buf), &st, c.AT_SYMLINK_NOFOLLOW);
            break :blk rc == 0;
        };
        if (!exists) {
            _ = dir_path;
            _ = is_dir;
            return cand;
        }
        allocator.free(cand);
    }
    return error.NameConflict;
}

fn openDirFd(path: []const u8) !i32 {
    const z = try zutil.dupeZ(std.heap.page_allocator, path);
    defer std.heap.page_allocator.free(z);
    const fd = c.open(z.ptr, c.O_RDONLY | c.O_DIRECTORY | c.O_CLOEXEC);
    if (fd < 0) return error.OpenDirFailed;
    return fd;
}

fn createDirClashFree(allocator: Alloc, parent_fd: i32, parent_path: []const u8, base_name: []const u8) !struct { name: []u8, path: []u8 } {
    var i: u32 = 0;
    while (i < 10000) : (i += 1) {
        const cand = if (i == 0)
            try allocator.dupe(u8, base_name)
        else
            try std.fmt.allocPrint(allocator, "{s}.{d}", .{ base_name, i });
        errdefer allocator.free(cand);
        const cand_z = try zutil.dupeZ(allocator, cand);
        defer allocator.free(cand_z);
        const rc = c.mkdirat(parent_fd, cand_z.ptr, 0o755);
        if (rc == 0) {
            const full = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ parent_path, cand });
            return .{ .name = cand, .path = full };
        }
        const e = std.c._errno().*;
        allocator.free(cand);
        if (e != c.EEXIST) return error.MkdirFailed;
    }
    return error.NameConflict;
}

fn safeSymlinkTarget(link_rel: []const u8, target: []const u8) bool {
    if (target.len == 0) return false;
    if (std.mem.indexOfScalar(u8, target, 0) != null) return false;
    if (target[0] == '/') return false;
    var depth: usize = 0;
    // depth of link directory
    if (std.mem.lastIndexOfScalar(u8, link_rel, '/')) |slash| {
        var it = std.mem.splitScalar(u8, link_rel[0..slash], '/');
        while (it.next()) |seg| if (seg.len > 0) {
            depth += 1;
        };
    }
    var it = std.mem.splitScalar(u8, target, '/');
    while (it.next()) |seg| {
        if (seg.len == 0 or std.mem.eql(u8, seg, ".")) continue;
        if (std.mem.eql(u8, seg, "..")) {
            if (depth == 0) return false;
            depth -= 1;
        } else {
            depth += 1;
        }
    }
    return true;
}

const PreparedExtract = struct {
    allocator: Alloc,
    dest_paths: [](?[]u8),
    indices: std.ArrayList(u32),
    root_path: []u8,
    root_fd: i32,

    fn deinit(self: *PreparedExtract) void {
        for (self.dest_paths) |p| if (p) |s| self.allocator.free(s);
        self.allocator.free(self.dest_paths);
        self.indices.deinit(self.allocator);
        if (self.root_fd >= 0) _ = c.close(self.root_fd);
        self.allocator.free(self.root_path);
    }
};

const ExtractMode = enum { here, to };

fn prepareExtract(
    allocator: Alloc,
    archive: *const sz.Archive,
    archive_path: []const u8,
    dest_dir: []const u8,
    mode: ExtractMode,
) !PreparedExtract {
    const entries = archive.entries();
    const dest_z = try zutil.dupeZ(allocator, dest_dir);
    defer allocator.free(dest_z);
    try mkdirP(dest_dir);
    const dest_fd = c.open(dest_z.ptr, c.O_RDONLY | c.O_DIRECTORY | c.O_CLOEXEC);
    if (dest_fd < 0) return error.OpenDirFailed;
    defer _ = c.close(dest_fd);

    // Top-level names in order
    var top_names: std.ArrayList([]const u8) = .empty;
    defer top_names.deinit(allocator);
    for (entries) |e| {
        if (e.unsafe_path or e.path.len == 0) continue;
        const top = if (std.mem.indexOfScalar(u8, e.path, '/')) |s| e.path[0..s] else e.path;
        var seen = false;
        for (top_names.items) |t| if (std.mem.eql(u8, t, top)) {
            seen = true;
            break;
        };
        if (!seen) try top_names.append(allocator, top);
    }
    if (top_names.items.len == 0) return error.NoSafeEntries;

    var root_path: []u8 = undefined;
    var prefix_map = std.StringHashMap([]u8).init(allocator);
    defer {
        var it = prefix_map.valueIterator();
        while (it.next()) |v| allocator.free(v.*);
        prefix_map.deinit();
    }
    var single_nonclash: ?[]u8 = null;
    defer if (single_nonclash) |s| allocator.free(s);

    if (mode == .here and top_names.items.len > 1) {
        const base = basename(archive_path);
        const stem = volume.archiveStem(base);
        const created = try createDirClashFree(allocator, dest_fd, dest_dir, if (stem.len > 0) stem else "archive");
        allocator.free(created.name);
        root_path = created.path;
    } else {
        root_path = try allocator.dupe(u8, dest_dir);
        if (mode == .here and top_names.items.len == 1) {
            single_nonclash = try nonClashName(allocator, dest_fd, dest_dir, top_names.items[0], false);
        } else {
            for (top_names.items) |top| {
                const nc = try nonClashName(allocator, dest_fd, dest_dir, top, false);
                try prefix_map.put(top, nc);
            }
        }
    }
    errdefer allocator.free(root_path);

    const root_fd = try openDirFd(root_path);
    errdefer _ = c.close(root_fd);

    var prep = PreparedExtract{
        .allocator = allocator,
        .dest_paths = try allocator.alloc(?[]u8, entries.len),
        .indices = .empty,
        .root_path = root_path,
        .root_fd = root_fd,
    };
    for (prep.dest_paths) |*p| p.* = null;
    errdefer prep.deinit();

    for (entries, 0..) |e, idx| {
        if (e.unsafe_path or e.path.len == 0) continue;
        if (safety.checkEntrySize(e.size)) |_| {} else |_| continue;

        const mapped: []u8 = blk: {
            if (mode == .here and top_names.items.len == 1) {
                if (std.mem.indexOfScalar(u8, e.path, '/')) |s| {
                    break :blk try std.fmt.allocPrint(allocator, "{s}{s}", .{ single_nonclash.?, e.path[s..] });
                } else {
                    break :blk try allocator.dupe(u8, single_nonclash.?);
                }
            } else if (mode == .here and top_names.items.len > 1) {
                break :blk try allocator.dupe(u8, e.path);
            } else {
                const top = if (std.mem.indexOfScalar(u8, e.path, '/')) |s| e.path[0..s] else e.path;
                const rep = prefix_map.get(top) orelse top;
                if (std.mem.indexOfScalar(u8, e.path, '/')) |s| {
                    break :blk try std.fmt.allocPrint(allocator, "{s}{s}", .{ rep, e.path[s..] });
                } else {
                    break :blk try allocator.dupe(u8, rep);
                }
            }
        };
        prep.dest_paths[idx] = mapped;
        try prep.indices.append(allocator, @intCast(idx));
    }
    if (prep.indices.items.len == 0) return error.NoSafeEntries;

    // Pre-create directories and safe symlinks; files are created as data arrives.
    for (entries, 0..) |e, idx| {
        const rel = prep.dest_paths[idx] orelse continue;
        if (e.is_dir) {
            safety.ensureDirBeneath(root_fd, rel) catch {};
        } else if (e.is_symlink) {
            if (e.symlink_target.len > 0 and safeSymlinkTarget(rel, e.symlink_target)) {
                const rel_z = try zutil.dupeZ(allocator, rel);
                defer allocator.free(rel_z);
                const tgt_z = try zutil.dupeZ(allocator, e.symlink_target);
                defer allocator.free(tgt_z);
                if (std.mem.lastIndexOfScalar(u8, rel, '/')) |slash| {
                    safety.ensureDirBeneath(root_fd, rel[0..slash]) catch continue;
                }
                _ = c.symlinkat(tgt_z.ptr, root_fd, rel_z.ptr);
            }
        }
    }

    return prep;
}

fn cmdExtract(allocator: Alloc, args: []const []const u8) !u8 {
    var mode: ?ExtractMode = null;
    var dest_dir: ?[]const u8 = null;
    var folder: ?[]const u8 = null;
    var no_dialog = false;
    var archives: std.ArrayList([]const u8) = .empty;
    defer archives.deinit(allocator);

    var i: usize = 0;
    var end_opts = false;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (!end_opts and std.mem.eql(u8, a, "--")) {
            end_opts = true;
        } else if (!end_opts and std.mem.eql(u8, a, "--here")) {
            mode = .here;
        } else if (!end_opts and std.mem.eql(u8, a, "--to")) {
            mode = .to;
            if (i + 1 < args.len and (args[i + 1].len == 0 or args[i + 1][0] != '-')) {
                i += 1;
                dest_dir = args[i];
            } else {
                dest_dir = null; // ask via dialog later
            }
        } else if (!end_opts and std.mem.eql(u8, a, "--folder")) {
            i += 1;
            if (i >= args.len) return 2;
            folder = args[i];
        } else if (!end_opts and std.mem.eql(u8, a, "--no-dialog")) {
            no_dialog = true;
        } else if (!end_opts and std.mem.eql(u8, a, "--file-selection")) {
            mode = .to;
            dest_dir = null;
        } else if (!end_opts and a.len > 0 and a[0] == '-' and !std.mem.eql(u8, a, "-")) {
            stderrPrint("md-archive extract: unknown option: {s}\n", .{a});
            return 2;
        } else {
            try archives.append(allocator, a);
        }
    }
    if (archives.items.len == 0) {
        stderrPrint("md-archive extract: archive path required\n", .{});
        return 2;
    }
    const eff_mode: ExtractMode = mode orelse .here;

    // Deduplicate multivolume selections
    const dedup = volume.deduplicateSelection(allocator, archives.items) catch |e| {
        stderrPrint("md-archive extract: {s}\n", .{@errorName(e)});
        return 1;
    };
    defer {
        for (dedup) |p| allocator.free(p);
        allocator.free(dedup);
    }

    // Resolve destination for --to
    var chosen_dir: ?[]u8 = null;
    defer if (chosen_dir) |d| allocator.free(d);
    if (eff_mode == .to) {
        if (dest_dir) |d| {
            chosen_dir = try allocator.dupe(u8, d);
        } else if (!no_dialog) {
            const sel = dialog.fileSelect(allocator, "Extract to folder", true, false, null);
            if (sel) |s| {
                chosen_dir = s;
            } else {
                return 1; // cancelled
            }
        } else {
            chosen_dir = try allocator.dupe(u8, ".");
        }
    } else {
        chosen_dir = try allocator.dupe(u8, folder orelse ".");
    }

    var rc: u8 = 0;
    for (dedup) |arch_path| {
        ensureNotMissingVolume(allocator, arch_path, no_dialog) catch {
            rc = 1;
            continue;
        };
        const archive_real = archiveRealPath(allocator, arch_path) catch |e| {
            const msg = std.fmt.allocPrint(allocator, "Cannot extract {s}: {s}", .{ arch_path, @errorName(e) }) catch null;
            defer if (msg) |m| allocator.free(m);
            if (no_dialog) stderrPrint("md-archive: {s}\n", .{msg orelse "cannot extract"}) else dialog.showError(allocator, "md-archive", msg orelse "Cannot extract archive");
            rc = 1;
            continue;
        };
        defer allocator.free(archive_real);

        var err_buf: [512]u8 = undefined;
        var open_ctx = OpenCtx{ .allocator = allocator, .archive_path = archive_real, .pw_state = .{ .allocator = allocator, .archive_path = archive_real } };
        defer if (open_ctx.pw_state.password) |pw| {
            std.crypto.secureZero(u8, pw);
            allocator.free(pw);
        };

        var arc = openArchiveCli(&open_ctx, archive_real, &err_buf) catch |e| {
            const msg = std.fmt.allocPrint(allocator, "Cannot extract {s}: {s}", .{ basename(arch_path), friendlyError(e, std.mem.sliceTo(&err_buf, 0)) }) catch null;
            defer if (msg) |m| allocator.free(m);
            if (no_dialog) stderrPrint("md-archive: {s}\n", .{msg orelse "cannot open"}) else dialog.showError(allocator, "md-archive", msg orelse "Cannot extract archive");
            rc = 1;
            continue;
        };
        defer arc.deinit();

        extractArchiveTo(allocator, &arc, archive_real, chosen_dir.?, eff_mode, &open_ctx.pw_state, no_dialog) catch |e| {
            const msg = std.fmt.allocPrint(allocator, "Extraction failed: {s}", .{@errorName(e)}) catch null;
            defer if (msg) |m| allocator.free(m);
            if (no_dialog) stderrPrint("md-archive: {s}\n", .{msg orelse "extraction failed"}) else dialog.showError(allocator, "md-archive", msg orelse "Extraction failed");
            rc = 1;
            continue;
        };
    }
    return rc;
}

fn extractArchiveTo(
    allocator: Alloc,
    arc: *const sz.Archive,
    archive_real: []const u8,
    dest_dir: []const u8,
    mode: ExtractMode,
    pw_state: *CliPwState,
    no_dialog: bool,
) !void {
    var prep = try prepareExtract(allocator, arc, archive_real, dest_dir, mode);
    defer prep.deinit();

    var total_bytes: u64 = 0;
    for (prep.indices.items) |idx| {
        const e = &arc.entries()[idx];
        if (!e.is_dir) total_bytes += e.size;
    }

    var sink = ExtractSink{
        .allocator = allocator,
        .root_fd = prep.root_fd,
        .entries = arc.entries(),
        .dest_paths = prep.dest_paths,
        .open_fds = std.AutoHashMap(u32, i32).init(allocator),
        .total_bytes = total_bytes,
    };
    defer sink.deinit();

    var progress: ?*dialog.Progress = null;
    if (!no_dialog) {
        progress = dialog.Progress.start(allocator, "Extracting", basename(archive_real), 0);
        sink.progress = progress;
    }
    defer if (progress) |p| p.finish();

    var cancel_flag: i32 = 0;
    sink.cancel_flag = &cancel_flag;

    var pw_ctx = CliPwCtx{ .state = pw_state, .password = null };
    const pw_prov = sz.PasswordProvider{ .ctx = &pw_ctx, .func = cliPasswordThunk };
    var err_buf: [512]u8 = undefined;

    // Use a copy of the Archive handle? Arc handle is opened once; extraction on it is fine.
    // But `arc` parameter is const; extract needs mutable. We pass through pointer cast: caller allows mutation.
    var arc_mut: *sz.Archive = @constCast(arc);
    var attempt: usize = 0;
    while (attempt < 5) : (attempt += 1) {
        arc_mut.extract(
            prep.indices.items,
            &pw_prov,
            ExtractSink.onData,
            ExtractSink.onDone,
            &sink,
            &cancel_flag,
            &err_buf,
        ) catch |e| {
            const wrong_pw = (e == error.WrongPassword) or (sink.err_msg != null and std.mem.eql(u8, sink.err_msg.?, "wrong password"));
            if (wrong_pw and !no_dialog and attempt + 1 < 5) {
                pw_state.failed_once = true;
                sink.failed = false;
                sink.err_msg = null;
                sink.closeCurrent();
                continue;
            }
            if (sink.failed) return error.ExtractFailed;
            return e;
        };
        break;
    }
    if (sink.failed) return error.ExtractFailed;
    if (cancel_flag != 0) return error.Cancelled;

    if (progress) |p| p.setPercent(100);
}

// ---------------- create ----------------

const OwnedCreate = struct {
    allocator: Alloc,
    items: std.ArrayList(sz.CreateItem) = .empty,
    owned: std.ArrayList([:0]u8) = .empty,

    fn deinit(self: *OwnedCreate) void {
        for (self.owned.items) |s| self.allocator.free(s);
        self.owned.deinit(self.allocator);
        self.items.deinit(self.allocator);
    }

    fn keep(self: *OwnedCreate, s: []const u8) ![:0]u8 {
        const z = try zutil.dupeZ(self.allocator, s);
        try self.owned.append(self.allocator, z);
        return z;
    }
};

fn statMtime(st: *const c.struct_stat) struct { sec: i64, nsec: u32 } {
    return .{ .sec = @intCast(st.st_mtim.tv_sec), .nsec = @intCast(@max(0, st.st_mtim.tv_nsec)) };
}

fn readSymlinkAlloc(allocator: Alloc, path: []const u8) ![]u8 {
    var buf: [4096]u8 = undefined;
    const z = try zutil.dupeZ(allocator, path);
    defer allocator.free(z);
    const n = c.readlink(z.ptr, &buf, buf.len);
    if (n < 0) return error.ReadlinkFailed;
    return allocator.dupe(u8, buf[0..@intCast(n)]);
}

fn collectPath(allocator: Alloc, oc: *OwnedCreate, fs_path: []const u8, arc_path: []const u8) !void {
    const z = try zutil.dupeZ(allocator, fs_path);
    defer allocator.free(z);
    var st: c.struct_stat = undefined;
    if (c.lstat(z.ptr, &st) != 0) return error.StatFailed;

    const mt = statMtime(&st);
    const mode: u32 = @intCast(st.st_mode);

    if (c.S_ISDIR(st.st_mode)) {
        try oc.items.append(allocator, .{
            .fs_path = try oc.keep(fs_path),
            .arc_path = try oc.keep(arc_path),
            .size = 0,
            .mtime_sec = mt.sec,
            .mtime_nsec = mt.nsec,
            .posix_mode = mode,
            .is_dir = true,
            .is_symlink = false,
        });
        const dir = c.opendir(z.ptr) orelse return error.OpenDirFailed;
        defer _ = c.closedir(dir);
        while (c.readdir(dir)) |ent| {
            const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&ent.*.d_name)), 0);
            if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) continue;
            const child_fs = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ fs_path, name });
            defer allocator.free(child_fs);
            const child_arc = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ arc_path, name });
            defer allocator.free(child_arc);
            collectPath(allocator, oc, child_fs, child_arc) catch continue;
        }
        return;
    }
    if (c.S_ISLNK(st.st_mode)) {
        const tgt = readSymlinkAlloc(allocator, fs_path) catch return;
        defer allocator.free(tgt);
        try oc.items.append(allocator, .{
            .fs_path = try oc.keep(fs_path),
            .arc_path = try oc.keep(arc_path),
            .size = 0,
            .mtime_sec = mt.sec,
            .mtime_nsec = mt.nsec,
            .posix_mode = mode,
            .is_dir = false,
            .is_symlink = true,
            .symlink_target = try oc.keep(tgt),
        });
        return;
    }
    if (!c.S_ISREG(st.st_mode)) return;
    try oc.items.append(allocator, .{
        .fs_path = try oc.keep(fs_path),
        .arc_path = try oc.keep(arc_path),
        .size = @intCast(st.st_size),
        .mtime_sec = mt.sec,
        .mtime_nsec = mt.nsec,
        .posix_mode = mode,
        .is_dir = false,
        .is_symlink = false,
    });
}

fn extensionForFormat(format: []const u8) []const u8 {
    if (std.mem.eql(u8, format, "zip")) return ".zip";
    if (std.mem.eql(u8, format, "7z")) return ".7z";
    if (std.mem.eql(u8, format, "tar")) return ".tar";
    if (std.mem.eql(u8, format, "tar.gz") or std.mem.eql(u8, format, "tgz")) return ".tar.gz";
    if (std.mem.eql(u8, format, "tar.xz") or std.mem.eql(u8, format, "txz")) return ".tar.xz";
    if (std.mem.eql(u8, format, "tar.bz2") or std.mem.eql(u8, format, "tbz2")) return ".tar.bz2";
    if (std.mem.eql(u8, format, "tar.zst") or std.mem.eql(u8, format, "tzst")) return ".tar.zst";
    if (std.mem.eql(u8, format, "gz")) return ".gz";
    if (std.mem.eql(u8, format, "bz2")) return ".bz2";
    if (std.mem.eql(u8, format, "xz")) return ".xz";
    return "";
}

fn normalizeFormat(fmt: []const u8) []const u8 {
    if (std.mem.eql(u8, fmt, "tgz")) return "tar.gz";
    if (std.mem.eql(u8, fmt, "txz")) return "tar.xz";
    if (std.mem.eql(u8, fmt, "tbz2") or std.mem.eql(u8, fmt, "tbz")) return "tar.bz2";
    if (std.mem.eql(u8, fmt, "tzst")) return "tar.zst";
    if (std.mem.eql(u8, fmt, "zst")) return "tar.zst";
    return fmt;
}

const CreateProgressCtx = struct {
    progress: ?*dialog.Progress = null,
    cancel_flag: *volatile i32,
    allocator: Alloc,
};

fn createProgressFn(ctx: ?*anyopaque, completed: u64, total: u64) bool {
    const pc: *CreateProgressCtx = @ptrCast(@alignCast(ctx.?));
    var cancelled = false;
    if (pc.progress) |p| {
        if (total > 0) {
            const pct: u32 = @intCast(@min(@as(u64, 99), (completed * 100) / total));
            p.setPercent(pct);
        }
        if (p.pollCancelled()) cancelled = true;
    }
    if (cancelled) {
        pc.cancel_flag.* = 1;
        return false;
    }
    return true;
}

fn finishName(allocator: Alloc, input_name: []const u8, format: []const u8) ![]u8 {
    const ext = extensionForFormat(format);
    if (ext.len == 0) return allocator.dupe(u8, input_name);
    if (input_name.len >= ext.len and std.ascii.eqlIgnoreCase(input_name[input_name.len - ext.len ..], ext)) {
        return allocator.dupe(u8, input_name);
    }
    // Avoid duplicate obvious archive extension like name.zip + .7z? If name ends with known archive ext and user picked another, still append? Keep simple append.
    return std.fmt.allocPrint(allocator, "{s}{s}", .{ input_name, ext });
}

fn readPasswordFromFd(allocator: Alloc, fd: i32) ?[]u8 {
    var buf: [1024]u8 = undefined;
    defer std.crypto.secureZero(u8, &buf);
    var total: usize = 0;
    while (total < buf.len) {
        const n = c.read(fd, buf[total..].ptr, buf.len - total);
        if (n < 0) {
            if (std.c._errno().* == c.EINTR) continue;
            break;
        }
        if (n == 0) break;
        total += @intCast(n);
        if (std.mem.indexOfScalar(u8, buf[0..total], '\n') != null) break;
    }
    var len = total;
    if (std.mem.indexOfScalar(u8, buf[0..len], '\n')) |nl| len = nl;
    while (len > 0 and buf[len - 1] == '\r') len -= 1;
    if (len == 0) return null;
    return allocator.dupe(u8, buf[0..len]) catch null;
}

fn cmdCreate(allocator: Alloc, args: []const []const u8) !u8 {
    var folder: []const u8 = ".";
    var name_opt: ?[]const u8 = null;
    var format_opt: ?[]const u8 = null;
    var password_stdin = false;
    var password_fd: ?i32 = null;
    var encrypt_headers = false;
    var interactive = false;
    var no_dialog = false;
    var level: i32 = -1;
    var files: std.ArrayList([]const u8) = .empty;
    defer files.deinit(allocator);

    var i: usize = 0;
    var end_opts = false;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (!end_opts and std.mem.eql(u8, a, "--")) {
            end_opts = true;
        } else if (!end_opts and std.mem.eql(u8, a, "--dialog")) {
            interactive = true;
        } else if (!end_opts and std.mem.eql(u8, a, "--no-dialog")) {
            no_dialog = true;
        } else if (!end_opts and std.mem.eql(u8, a, "--folder")) {
            i += 1;
            if (i >= args.len) return 2;
            folder = args[i];
        } else if (!end_opts and std.mem.eql(u8, a, "--name")) {
            i += 1;
            if (i >= args.len) return 2;
            name_opt = args[i];
        } else if (!end_opts and std.mem.eql(u8, a, "--format")) {
            i += 1;
            if (i >= args.len) return 2;
            format_opt = args[i];
        } else if (!end_opts and std.mem.eql(u8, a, "--password-stdin")) {
            password_stdin = true;
        } else if (!end_opts and std.mem.eql(u8, a, "--password-fd")) {
            i += 1;
            if (i >= args.len) return 2;
            password_fd = std.fmt.parseInt(i32, args[i], 10) catch return 2;
        } else if (!end_opts and std.mem.eql(u8, a, "--encrypt-headers")) {
            encrypt_headers = true;
        } else if (!end_opts and std.mem.eql(u8, a, "--level")) {
            i += 1;
            if (i >= args.len) return 2;
            level = std.fmt.parseInt(i32, args[i], 10) catch -1;
        } else if (!end_opts and a.len > 0 and a[0] == '-' and !std.mem.eql(u8, a, "-")) {
            stderrPrint("md-archive create: unknown option: {s}\n", .{a});
            return 2;
        } else {
            try files.append(allocator, a);
        }
    }
    if (files.items.len == 0) {
        stderrPrint("md-archive create: at least one file or directory is required\n", .{});
        return 2;
    }

    const first_base = basename(files.items[0]);
    const first_stem = volume.archiveStem(first_base);
    const default_name = try allocator.dupe(u8, if (first_stem.len > 0) first_stem else "archive");
    defer allocator.free(default_name);

    var chosen_name: ?[]u8 = null;
    defer if (chosen_name) |n| allocator.free(n);
    var chosen_format: ?[]u8 = null;
    defer if (chosen_format) |f| allocator.free(f);
    var own_password: ?[]u8 = null;
    defer if (own_password) |p| {
        std.crypto.secureZero(u8, p);
        allocator.free(p);
    };

    if (password_stdin) {
        own_password = readPasswordFromFd(allocator, c.STDIN_FILENO);
    } else if (password_fd) |pfd| {
        own_password = readPasswordFromFd(allocator, pfd);
    }

    if (name_opt) |n| chosen_name = try allocator.dupe(u8, n);
    if (format_opt) |f| chosen_format = try allocator.dupe(u8, normalizeFormat(f));

    if (interactive and !no_dialog and (chosen_name == null or chosen_format == null)) {
        const res = dialog.showForms(
            allocator,
            "Create Archive",
            "Archive name and format",
            "Name",
            default_name,
            "Format",
            "zip|7z|tar.gz|tar.xz|tar.bz2",
        );
        if (res) |r| {
            defer allocator.free(r.entry);
            defer allocator.free(r.combo);
            if (chosen_name == null) {
                const nm = if (r.entry.len > 0) r.entry else default_name;
                chosen_name = try allocator.dupe(u8, nm);
            }
            if (chosen_format == null) {
                const fm = normalizeFormat(trimSpaces(r.combo));
                chosen_format = try allocator.dupe(u8, if (fm.len > 0) fm else "zip");
            }
        } else {
            return 1; // cancelled or no dialog
        }

        const fmt_now = chosen_format orelse "zip";
        if (own_password == null and (std.mem.eql(u8, fmt_now, "zip") or std.mem.eql(u8, fmt_now, "7z"))) {
            if (dialog.confirmQuestion(allocator, "Create Archive", "Protect the archive with a password?")) {
                var pw_buf: [1024]u8 = undefined;
                defer std.crypto.secureZero(u8, &pw_buf);
                if (dialog.askPassword(allocator, "Archive password", &pw_buf) == .provided) {
                    const plen = std.mem.indexOfScalar(u8, &pw_buf, 0) orelse 0;
                    if (plen > 0) {
                        own_password = try allocator.dupe(u8, pw_buf[0..plen]);
                        if (std.mem.eql(u8, fmt_now, "7z")) {
                            if (dialog.confirmQuestion(allocator, "Create Archive", "Also encrypt the file names (7z header encryption)?")) {
                                encrypt_headers = true;
                            }
                        }
                    }
                }
            }
        }
    }

    if (chosen_name == null) chosen_name = try allocator.dupe(u8, default_name);
    if (chosen_format == null) chosen_format = try allocator.dupe(u8, "zip");

    const fmt_slice: []const u8 = chosen_format.?;
    // Match requested extension: if name ends with known format and user didn't select format explicitly, infer? Keep given format.
    const final_name = try finishName(allocator, chosen_name.?, fmt_slice);
    defer allocator.free(final_name);

    // Ensure folder exists
    mkdirP(folder) catch {};

    // Pick non-clashing output path in folder
    var out_final: []u8 = undefined;
    {
        const folder_z = try zutil.dupeZ(allocator, folder);
        defer allocator.free(folder_z);
        try mkdirP(folder);
        const dfd = c.open(folder_z.ptr, c.O_RDONLY | c.O_DIRECTORY | c.O_CLOEXEC);
        if (dfd < 0) {
            stderrPrint("md-archive create: cannot open folder '{s}'\n", .{folder});
            return 1;
        }
        defer _ = c.close(dfd);
        const nc = nonClashName(allocator, dfd, folder, final_name, false) catch {
            stderrPrint("md-archive create: cannot choose output name\n", .{});
            return 1;
        };
        defer allocator.free(nc);
        out_final = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ folder, nc });
    }
    defer allocator.free(out_final);

    // Collect items
    var oc = OwnedCreate{ .allocator = allocator };
    defer oc.deinit();
    for (files.items) |fpath| {
        const base = basename(fpath);
        if (base.len == 0) continue;
        collectPath(allocator, &oc, fpath, base) catch |e| {
            const msg = std.fmt.allocPrint(allocator, "Cannot add {s}: {s}", .{ fpath, @errorName(e) }) catch null;
            defer if (msg) |m| allocator.free(m);
            if (no_dialog) stderrPrint("md-archive: {s}\n", .{msg orelse "cannot add file"}) else dialog.showError(allocator, "md-archive", msg orelse "Cannot add file");
            return 1;
        };
    }
    if (oc.items.items.len == 0) {
        stderrPrint("md-archive create: no files to add\n", .{});
        return 1;
    }

    const pw_slice: ?[:0]u8 = if (own_password) |p| (try zutil.dupeZ(allocator, p)) else null;
    defer if (pw_slice) |p| {
        std.crypto.secureZero(u8, p);
        allocator.free(p);
    };

    const use_encrypt_headers = encrypt_headers and std.mem.eql(u8, fmt_slice, "7z");

    var progress: ?*dialog.Progress = null;
    if (!no_dialog) {
        progress = dialog.Progress.start(allocator, "Creating Archive", final_name, 0);
    }
    defer if (progress) |p| p.finish();

    var cancel_flag: i32 = 0;
    var pctx = CreateProgressCtx{
        .progress = progress,
        .cancel_flag = &cancel_flag,
        .allocator = allocator,
    };
    var err_buf: [512]u8 = undefined;
    sz.create(
        allocator,
        out_final,
        fmt_slice,
        oc.items.items,
        pw_slice,
        use_encrypt_headers,
        level,
        createProgressFn,
        &pctx,
        &cancel_flag,
        &err_buf,
    ) catch |e| {
        if (e == error.Unsupported) {
            const detail = std.mem.sliceTo(&err_buf, 0);
            const msg = if (detail.len > 0) detail else "Format is not supported for creation";
            if (no_dialog) stderrPrint("md-archive create: {s}\n", .{msg}) else dialog.showError(allocator, "md-archive", msg);
            return 1;
        }
        if (e == error.Cancelled) {
            // Remove partial output
            const z = zutil.dupeZ(allocator, out_final) catch null;
            if (z) |zz| {
                _ = c.unlink(zz.ptr);
                allocator.free(zz);
            }
            return 1;
        }
        const msg = std.fmt.allocPrint(allocator, "Failed to create archive: {s}", .{@errorName(e)}) catch null;
        defer if (msg) |m| allocator.free(m);
        if (no_dialog) stderrPrint("md-archive: {s}\n", .{msg orelse "failed"}) else dialog.showError(allocator, "md-archive", msg orelse "Failed to create archive");
        return 1;
    };
    if (progress) |p| p.setPercent(100);
    stdoutPrint("{s}\n", .{out_final});
    return 0;
}

fn trimSpaces(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\r\n");
}

// ---------------- entry point ----------------

pub fn main(init: std.process.Init) !void {
    _ = c.signal(c.SIGPIPE, c.SIG_IGN);

    const allocator = std.heap.c_allocator;

    const arg_arena = init.arena.allocator();
    const argv = try init.minimal.args.toSlice(arg_arena);

    if (argv.len < 2) {
        usage();
        std.process.exit(2);
    }

    const cmd = argv[1];
    const rest = argv[2..];

    var code: u8 = 0;
    if (std.mem.eql(u8, cmd, "--help") or std.mem.eql(u8, cmd, "-h") or std.mem.eql(u8, cmd, "help")) {
        usage();
        code = 0;
    } else if (std.mem.eql(u8, cmd, "--version") or std.mem.eql(u8, cmd, "version")) {
        stdoutPrint("md-archive 0.1.0 (7-Zip 26.06 backend)\n", .{});
        code = 0;
    } else if (std.mem.eql(u8, cmd, "open")) {
        code = cmdOpen(allocator, rest) catch |e| blk: {
            stderrPrint("md-archive open: {s}\n", .{@errorName(e)});
            break :blk 1;
        };
    } else if (std.mem.eql(u8, cmd, "mount")) {
        code = cmdMount(allocator, rest) catch |e| blk: {
            stderrPrint("md-archive mount: {s}\n", .{@errorName(e)});
            break :blk 1;
        };
    } else if (std.mem.eql(u8, cmd, "umount") or std.mem.eql(u8, cmd, "unmount")) {
        code = cmdUmount(allocator, rest) catch |e| blk: {
            stderrPrint("md-archive umount: {s}\n", .{@errorName(e)});
            break :blk 1;
        };
    } else if (std.mem.eql(u8, cmd, "list") or std.mem.eql(u8, cmd, "ls")) {
        code = cmdList(allocator, rest) catch |e| blk: {
            stderrPrint("md-archive list: {s}\n", .{@errorName(e)});
            break :blk 1;
        };
    } else if (std.mem.eql(u8, cmd, "extract") or std.mem.eql(u8, cmd, "x")) {
        code = cmdExtract(allocator, rest) catch |e| blk: {
            stderrPrint("md-archive extract: {s}\n", .{@errorName(e)});
            break :blk 1;
        };
    } else if (std.mem.eql(u8, cmd, "create") or std.mem.eql(u8, cmd, "c")) {
        code = cmdCreate(allocator, rest) catch |e| blk: {
            stderrPrint("md-archive create: {s}\n", .{@errorName(e)});
            break :blk 1;
        };
    } else if (std.mem.eql(u8, cmd, "formats")) {
        try sz.init();
        const n = sz.formatCount();
        var i: u32 = 0;
        while (i < n) : (i += 1) {
            stdoutPrint("{s}: {s}\n", .{ sz.formatName(i), c.md7z_format_exts(i) });
        }
        code = 0;
    } else {
        stderrPrint("md-archive: unknown command '{s}'\n", .{cmd});
        usage();
        code = 2;
    }
    std.process.exit(code);
}

test {
    _ = safety;
    _ = volume;
    _ = sync;
    _ = @import("sevenzip.zig");
}
