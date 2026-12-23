const std = @import("std");
const zutil = @import("zutil.zig");
const sz = @import("sevenzip.zig");
const dialog = @import("dialog.zig");
const volume = @import("volume.zig");
const safety = @import("safety.zig");
const fuse_mount = @import("fuse_mount.zig");
const fuse_fs = @import("fuse_fs.zig");
const sync = @import("sync.zig");

const c = @import("c");

const Alloc = std.mem.Allocator;

fn stderrPrint(comptime fmt: []const u8, args: anytype) void {
    var buf: [4096]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, fmt, args) catch return;
    _ = zutil.writeAll(c.STDERR_FILENO, msg);
}

fn stdoutPrint(comptime fmt: []const u8, args: anytype) void {
    var buf: [8192]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, fmt, args) catch return;
    _ = zutil.writeAll(c.STDOUT_FILENO, msg);
}

/// Reports an error on stderr with --no-dialog, otherwise in a dialog.
fn report(allocator: Alloc, no_dialog: bool, comptime fmt: []const u8, args: anytype) void {
    const owned = std.fmt.allocPrint(allocator, fmt, args) catch null;
    defer if (owned) |m| allocator.free(m);
    const msg = owned orelse "out of memory";
    if (no_dialog) stderrPrint("md-archive: {s}\n", .{msg}) else dialog.showError(allocator, "md-archive", msg);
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
    _ = zutil.writeAll(c.STDERR_FILENO, text);
}

fn isDir(path_z: [:0]const u8) bool {
    var st: c.struct_stat = undefined;
    if (c.stat(path_z.ptr, &st) != 0) return false;
    return c.S_ISDIR(st.st_mode);
}

fn archiveRealPath(allocator: Alloc, path: []const u8) ![]u8 {
    // Resolve non-first volume to first volume for opening
    const first = try volume.resolveFirstVolume(allocator, path);
    defer allocator.free(first);
    return fuse_mount.realpathAlloc(allocator, first);
}

fn ensureNotMissingVolume(allocator: Alloc, path: []const u8, no_dialog: bool) !void {
    var hint: []const u8 = "\nOpen the first volume of the archive instead.";
    const missing = try volume.missingFirstVolumeName(allocator, path) orelse blk: {
        hint = "";
        break :blk try volume.checkSplitGap(allocator, path) orelse return;
    };
    defer allocator.free(missing);
    var buf: [1024]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, "Missing volume: {s}{s}", .{ missing, hint }) catch "Missing archive volume";
    if (no_dialog) {
        stderrPrint("md-archive error: {s}\n", .{msg});
    } else {
        dialog.showError(allocator, "md-archive", msg);
    }
    return error.MissingVolume;
}

/// In a forked child: points stdin/stdout/stderr at /dev/null.
fn detachStdio() void {
    const devnull = c.open("/dev/null", c.O_RDWR);
    if (devnull >= 0) {
        _ = c.dup2(devnull, c.STDIN_FILENO);
        _ = c.dup2(devnull, c.STDOUT_FILENO);
        _ = c.dup2(devnull, c.STDERR_FILENO);
        if (devnull > 2) _ = c.close(devnull);
    }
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
        // Detach stdio in grandchild so caller never blocks on Thunar
        detachStdio();
        var argv = [_:null]?[*:0]const u8{ "thunar", mp_z.ptr, null };
        _ = c.execvp("thunar", @ptrCast(&argv));
        // Fallback: xdg-open
        var argv2 = [_:null]?[*:0]const u8{ "xdg-open", mp_z.ptr, null };
        _ = c.execvp("xdg-open", @ptrCast(&argv2));
        c._exit(127);
    }
    _ = c.waitpid(pid, null, 0);
}

fn spawnMountDaemon(allocator: Alloc, archive_real: []const u8, idle_timeout_sec: u64, cache_cap_mb: u64) !c.pid_t {
    // Re-exec self as: md-archive mount --foreground --idle-timeout N --cache-cap-mb M <archive>
    const self_exe = readSymlinkAlloc(allocator, "/proc/self/exe") catch try allocator.dupe(u8, "md-archive");
    defer allocator.free(self_exe);

    const self_z = try allocator.dupeSentinel(u8, self_exe, 0);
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
        // New session so we don't die with caller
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
        if (fuse_mount.checkMountStatus(allocator, mountpoint) == .mounted_alive) return true;
        if (c.waitpid(daemon_pid, null, c.WNOHANG) == daemon_pid) break;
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

    const mountpoint = fuse_mount.defaultMountpoint(allocator, archive_real) catch {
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
    defer if (password) |p| zutil.freeSecret(allocator, p);

    var archive: sz.Archive = undefined;
    var opened = false;
    var attempt: usize = 0;
    while (attempt < 5) : (attempt += 1) {
        var pw_ctx = struct {
            pw: ?[]const u8,
            pub fn f(ctx: ?*anyopaque, out_buf: []u8) sz.PasswordStatus {
                const self: *@This() = @ptrCast(@alignCast(ctx.?));
                const p = self.pw orelse return .unavailable;
                return sz.providePassword(out_buf, p);
            }
        }{ .pw = password };
        const pw_prov = sz.PasswordProvider{ .ctx = @ptrCast(&pw_ctx), .func = @TypeOf(pw_ctx).f };
        const prov_ptr: ?*const sz.PasswordProvider = if (password != null) &pw_prov else null;

        if (sz.Archive.open(allocator, archive_real, prov_ptr, &err_buf)) |a| {
            archive = a;
            opened = true;
            break;
        } else |err| {
            if (err == error.WrongPassword) {
                if (password) |old| {
                    zutil.freeSecret(allocator, old);
                    password = null;
                }
                const title = if (attempt == 0)
                    std.fmt.allocPrint(allocator, "Password for {s}", .{zutil.basename(archive_real)}) catch null
                else
                    std.fmt.allocPrint(allocator, "Wrong password — retry for {s}", .{zutil.basename(archive_real)}) catch null;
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

    var server = fuse_fs.FuseServer.init(
        allocator,
        &archive,
        mountpoint,
        cache_dir,
        password,
        .{
            .idle_timeout_sec = idle_timeout_sec,
            .cache_cap = cache_cap_mb * 1024 * 1024,
        },
    ) catch |err| {
        stderrPrint("md-archive: failed to initialize FUSE server: {s}\n", .{@errorName(err)});
        return 1;
    };
    defer server.deinit();

    const fsname = zutil.basename(archive_real);
    server.mount(fsname) catch |err| {
        stderrPrint("md-archive: FUSE mount failed: {s}\n", .{@errorName(err)});
        dialog.showError(allocator, "md-archive", "Failed to mount archive (is FUSE available? is fusermount3 installed?)");
        return 1;
    };

    // Serve until unmounted / idle / destroyed
    server.serve();

    // Unmount if still mounted; server.deinit removes the cache.
    if (fuse_mount.checkMountStatus(allocator, mountpoint) != .not_mounted) {
        fuse_mount.unmount(allocator, mountpoint, true) catch {};
    }

    // Try to remove mountpoint dir (only if empty)
    const mp_z = allocator.dupeSentinel(u8, mountpoint, 0) catch return 0;
    defer allocator.free(mp_z);
    _ = c.rmdir(mp_z.ptr);

    return 0;
}

// ---------------- Password provider for CLI operations ----------------

/// The password typed for one archive, kept for further opens and extraction.
const CliPassword = struct {
    allocator: Alloc,
    archive_path: []const u8,
    password: ?[]u8 = null,
    failed_once: bool = false,

    fn deinit(self: *CliPassword) void {
        if (self.password) |pw| zutil.freeSecret(self.allocator, pw);
    }
};

fn cliPasswordThunk(ctx: ?*anyopaque, out_buf: []u8) sz.PasswordStatus {
    const st: *CliPassword = @ptrCast(@alignCast(ctx.?));
    if (st.password) |pw| {
        if (!st.failed_once) return sz.providePassword(out_buf, pw);
    }
    var tmp: [1024]u8 = undefined;
    defer std.crypto.secureZero(u8, &tmp);
    @memset(&tmp, 0);
    const title = if (st.failed_once)
        std.fmt.allocPrint(st.allocator, "Wrong password — retry for {s}", .{zutil.basename(st.archive_path)}) catch return .unavailable
    else
        std.fmt.allocPrint(st.allocator, "{s} needs a password", .{zutil.basename(st.archive_path)}) catch return .unavailable;
    defer st.allocator.free(title);
    const status = dialog.askPassword(st.allocator, title, &tmp);
    if (status != .provided) return status;
    const len = std.mem.indexOfScalar(u8, &tmp, 0) orelse 0;
    if (len == 0) return .cancelled;
    if (st.password) |old| {
        zutil.freeSecret(st.allocator, old);
        st.password = null;
    }
    st.password = st.allocator.dupe(u8, tmp[0..len]) catch return .unavailable;
    st.failed_once = false;
    return sz.providePassword(out_buf, st.password.?);
}

fn openArchiveCli(pw: *CliPassword, err_buf: []u8) !sz.Archive {
    const prov = sz.PasswordProvider{ .ctx = pw, .func = cliPasswordThunk };
    var attempt: usize = 0;
    while (attempt < 5) : (attempt += 1) {
        if (sz.Archive.open(pw.allocator, pw.archive_path, &prov, err_buf)) |arc| {
            return arc;
        } else |err| {
            if (err == error.WrongPassword and attempt + 1 < 5) {
                pw.failed_once = true;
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
    const rp = archiveRealPath(allocator, path) catch |e| {
        stderrPrint("md-archive list: {s}: {s}\n", .{ path, friendlyError(e, "") });
        return 1;
    };
    defer allocator.free(rp);
    var pw = CliPassword{ .allocator = allocator, .archive_path = rp };
    defer pw.deinit();
    var arc = openArchiveCli(&pw, &oerr) catch |e| {
        stderrPrint("md-archive list: {s}: {s}\n", .{ path, friendlyError(e, &oerr) });
        return 1;
    };
    defer arc.deinit();
    listEntries(&arc);
    return 0;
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
    for (arc.entries) |e| {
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

        const mountpoint = fuse_mount.defaultMountpoint(allocator, archive_real) catch {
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
                const msg = std.fmt.allocPrint(allocator, "Failed to mount {s}\n(is fusermount3 installed?)", .{zutil.basename(p)}) catch null;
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
        const arg_z = allocator.dupeSentinel(u8, arg, 0) catch continue;
        defer allocator.free(arg_z);

        var target_mp: ?[]u8 = null;
        defer if (target_mp) |mp| allocator.free(mp);

        if (isDir(arg_z)) {
            if (fuse_mount.checkMountStatus(allocator, arg) != .not_mounted) {
                target_mp = allocator.dupe(u8, arg) catch null;
            } else if (fuse_mount.realpathAlloc(allocator, arg)) |rp| {
                defer allocator.free(rp);
                target_mp = fuse_mount.defaultMountpoint(allocator, rp) catch null;
            } else |_| {}
        } else {
            if (volume.resolveFirstVolume(allocator, arg)) |first| {
                defer allocator.free(first);
                if (fuse_mount.realpathAlloc(allocator, first)) |rp| {
                    defer allocator.free(rp);
                    target_mp = fuse_mount.defaultMountpoint(allocator, rp) catch null;
                } else |_| {
                    target_mp = fuse_mount.defaultMountpoint(allocator, arg) catch null;
                }
            } else |_| {
                target_mp = fuse_mount.defaultMountpoint(allocator, arg) catch null;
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
            const mp_z = allocator.dupeSentinel(u8, mp, 0) catch break;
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
    current_idx: ?u32 = null,
    current_fd: i32 = -1,
    failed: bool = false,
    wrong_password: bool = false,
    bytes_written: u64 = 0,
    total_bytes: u64 = 0,
    progress: ?*dialog.Progress = null,
    cancel_flag: *volatile i32,

    fn closeCurrent(self: *ExtractSink) void {
        if (self.current_fd >= 0) {
            _ = c.close(self.current_fd);
            self.current_fd = -1;
        }
        self.current_idx = null;
    }

    fn fail(self: *ExtractSink) bool {
        self.failed = true;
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
            self.current_fd = safety.openFileBeneathNoFollow(self.allocator, self.root_fd, rel) catch return self.fail();
            self.current_idx = index;
        }

        if (!zutil.writeAll(self.current_fd, data)) return self.fail();
        self.bytes_written += data.len;
        if (self.progress) |p| {
            p.setFraction(self.bytes_written, self.total_bytes);
            if (p.pollCancelled()) self.cancel_flag.* = 1;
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
            if (op_res == sz.c.MD7Z_OP_WRONG_PASSWORD) self.wrong_password = true;
            return self.fail();
        }
        if (self.failed) return false;
        if (index >= self.entries.len) return true;
        const entry = &self.entries[index];
        if (entry.is_dir or entry.is_symlink) return true;
        // Ensure zero-length files exist.
        if (!had_stream) {
            if (self.dest_paths[index]) |rel| {
                const fd = safety.openFileBeneathNoFollow(self.allocator, self.root_fd, rel) catch return self.fail();
                _ = c.fchmod(fd, 0o644);
                _ = c.close(fd);
            }
        }
        return true;
    }
};

/// `name`, or `name.N` for the Nth retry after a clash.
fn clashCandidate(allocator: Alloc, name: []const u8, n: u32) ![:0]u8 {
    if (n == 0) return allocator.dupeSentinel(u8, name, 0);
    return std.fmt.allocPrintSentinel(allocator, "{s}.{d}", .{ name, n }, 0);
}

fn nonClashName(allocator: Alloc, dir_fd: i32, name: []const u8) ![:0]u8 {
    var i: u32 = 0;
    while (i < 10000) : (i += 1) {
        const cand = try clashCandidate(allocator, name, i);
        if (cand.len >= 512) {
            allocator.free(cand);
            return error.PathTooLong;
        }
        var st: c.struct_stat = undefined;
        if (c.fstatat(dir_fd, cand.ptr, &st, c.AT_SYMLINK_NOFOLLOW) != 0) return cand;
        allocator.free(cand);
    }
    return error.NameConflict;
}

fn openDirFd(allocator: Alloc, path: []const u8) !i32 {
    const z = try allocator.dupeSentinel(u8, path, 0);
    defer allocator.free(z);
    const fd = c.open(z.ptr, c.O_RDONLY | c.O_DIRECTORY | c.O_CLOEXEC);
    if (fd < 0) return error.OpenDirFailed;
    return fd;
}

/// Creates a new directory named after `base_name` in the parent and returns its path.
fn createDirClashFree(allocator: Alloc, parent_fd: i32, parent_path: []const u8, base_name: []const u8) ![]u8 {
    var i: u32 = 0;
    while (i < 10000) : (i += 1) {
        const cand = try clashCandidate(allocator, base_name, i);
        defer allocator.free(cand);
        if (c.mkdirat(parent_fd, cand.ptr, 0o755) == 0) {
            return std.fmt.allocPrint(allocator, "{s}/{s}", .{ parent_path, cand });
        }
        if (std.c._errno().* != c.EEXIST) return error.MkdirFailed;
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
        _ = c.close(self.root_fd);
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
    const entries = archive.entries;
    try zutil.makePath(dest_dir, 0o755);
    const dest_fd = try openDirFd(allocator, dest_dir);
    defer _ = c.close(dest_fd);

    // Top-level names in order
    var top_names: std.ArrayList([]const u8) = .empty;
    defer top_names.deinit(allocator);
    for (entries) |e| {
        if (e.unsafe_path or e.path.len == 0) continue;
        const top = std.mem.sliceTo(e.path, '/');
        var seen = false;
        for (top_names.items) |t| if (std.mem.eql(u8, t, top)) {
            seen = true;
            break;
        };
        if (!seen) try top_names.append(allocator, top);
    }
    if (top_names.items.len == 0) return error.NoSafeEntries;

    // What each top-level name is renamed to, so nothing is overwritten.
    var renames = std.StringHashMap([:0]u8).init(allocator);
    defer {
        var it = renames.valueIterator();
        while (it.next()) |v| allocator.free(v.*);
        renames.deinit();
    }

    var prep = blk: {
        // --here with several top-level names extracts into a new folder.
        const root_path = if (mode == .here and top_names.items.len > 1) root: {
            const stem = volume.archiveStem(archive_path);
            break :root try createDirClashFree(allocator, dest_fd, dest_dir, if (stem.len > 0) stem else "archive");
        } else root: {
            for (top_names.items) |top| {
                try renames.put(top, try nonClashName(allocator, dest_fd, top));
            }
            break :root try allocator.dupe(u8, dest_dir);
        };
        errdefer allocator.free(root_path);

        const root_fd = try openDirFd(allocator, root_path);
        errdefer _ = c.close(root_fd);

        break :blk PreparedExtract{
            .allocator = allocator,
            .dest_paths = try allocator.alloc(?[]u8, entries.len),
            .indices = .empty,
            .root_path = root_path,
            .root_fd = root_fd,
        };
    };
    @memset(prep.dest_paths, null);
    errdefer prep.deinit();
    const root_fd = prep.root_fd;

    for (entries, 0..) |e, idx| {
        if (e.unsafe_path or e.path.len == 0) continue;
        if (e.size > safety.Limits.max_single_entry_size) continue;

        const top = std.mem.sliceTo(e.path, '/');
        const new_top: []const u8 = renames.get(top) orelse top;
        prep.dest_paths[idx] = try std.fmt.allocPrint(allocator, "{s}{s}", .{ new_top, e.path[top.len..] });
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
                const rel_z = try allocator.dupeSentinel(u8, rel, 0);
                defer allocator.free(rel_z);
                const tgt_z = try allocator.dupeSentinel(u8, e.symlink_target, 0);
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
            dest_dir = null; // ask via dialog later
            if (i + 1 < args.len and (args[i + 1].len == 0 or args[i + 1][0] != '-')) {
                i += 1;
                dest_dir = args[i];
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
            report(allocator, no_dialog, "Cannot extract {s}: {s}", .{ arch_path, @errorName(e) });
            rc = 1;
            continue;
        };
        defer allocator.free(archive_real);

        var err_buf: [512]u8 = undefined;
        var pw = CliPassword{ .allocator = allocator, .archive_path = archive_real };
        defer pw.deinit();

        var arc = openArchiveCli(&pw, &err_buf) catch |e| {
            report(allocator, no_dialog, "Cannot extract {s}: {s}", .{ zutil.basename(arch_path), friendlyError(e, std.mem.sliceTo(&err_buf, 0)) });
            rc = 1;
            continue;
        };
        defer arc.deinit();

        extractArchiveTo(allocator, &arc, chosen_dir.?, eff_mode, &pw, no_dialog) catch |e| {
            report(allocator, no_dialog, "Extraction failed: {s}", .{@errorName(e)});
            rc = 1;
            continue;
        };
    }
    return rc;
}

fn extractArchiveTo(
    allocator: Alloc,
    arc: *sz.Archive,
    dest_dir: []const u8,
    mode: ExtractMode,
    pw: *CliPassword,
    no_dialog: bool,
) !void {
    var prep = try prepareExtract(allocator, arc, pw.archive_path, dest_dir, mode);
    defer prep.deinit();

    var total_bytes: u64 = 0;
    for (prep.indices.items) |idx| {
        const e = &arc.entries[idx];
        if (!e.is_dir) total_bytes += e.size;
    }

    var cancel_flag: i32 = 0;
    var sink = ExtractSink{
        .allocator = allocator,
        .root_fd = prep.root_fd,
        .entries = arc.entries,
        .dest_paths = prep.dest_paths,
        .total_bytes = total_bytes,
        .cancel_flag = &cancel_flag,
    };
    defer sink.closeCurrent();

    if (!no_dialog) sink.progress = dialog.Progress.start(allocator, "Extracting", zutil.basename(pw.archive_path));
    defer if (sink.progress) |p| p.finish();

    const pw_prov = sz.PasswordProvider{ .ctx = pw, .func = cliPasswordThunk };
    var err_buf: [512]u8 = undefined;

    var attempt: usize = 0;
    while (attempt < 5) : (attempt += 1) {
        arc.extract(
            prep.indices.items,
            &pw_prov,
            ExtractSink.onData,
            ExtractSink.onDone,
            &sink,
            &cancel_flag,
            &err_buf,
        ) catch |e| {
            const wrong_pw = e == error.WrongPassword or sink.wrong_password;
            if (wrong_pw and !no_dialog and attempt + 1 < 5) {
                pw.failed_once = true;
                sink.failed = false;
                sink.wrong_password = false;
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

    if (sink.progress) |p| p.setPercent(100);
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
        const z = try self.allocator.dupeSentinel(u8, s, 0);
        try self.owned.append(self.allocator, z);
        return z;
    }
};

fn statMtime(st: *const c.struct_stat) struct { sec: i64, nsec: u32 } {
    return .{ .sec = @intCast(st.st_mtim.tv_sec), .nsec = @intCast(@max(0, st.st_mtim.tv_nsec)) };
}

fn readSymlinkAlloc(allocator: Alloc, path: []const u8) ![]u8 {
    var buf: [4096]u8 = undefined;
    const z = try allocator.dupeSentinel(u8, path, 0);
    defer allocator.free(z);
    const n = c.readlink(z.ptr, &buf, buf.len);
    if (n < 0) return error.ReadlinkFailed;
    return allocator.dupe(u8, buf[0..@intCast(n)]);
}

fn collectPath(allocator: Alloc, oc: *OwnedCreate, fs_path: []const u8, arc_path: []const u8) !void {
    const z = try allocator.dupeSentinel(u8, fs_path, 0);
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
    progress: ?*dialog.Progress,
    cancel_flag: *volatile i32,
};

fn createProgressFn(ctx: ?*anyopaque, completed: u64, total: u64) bool {
    const pc: *CreateProgressCtx = @ptrCast(@alignCast(ctx.?));
    const p = pc.progress orelse return true;
    p.setFraction(completed, total);
    if (!p.pollCancelled()) return true;
    pc.cancel_flag.* = 1;
    return false;
}

fn finishName(allocator: Alloc, input_name: []const u8, format: []const u8) ![]u8 {
    const ext = extensionForFormat(format);
    if (ext.len == 0 or std.ascii.endsWithIgnoreCase(input_name, ext)) return allocator.dupe(u8, input_name);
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
    const line = std.mem.trimEnd(u8, std.mem.sliceTo(buf[0..total], '\n'), "\r");
    if (line.len == 0) return null;
    return allocator.dupe(u8, line) catch null;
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

    const first_stem = volume.archiveStem(files.items[0]);
    const default_name = try allocator.dupe(u8, if (first_stem.len > 0) first_stem else "archive");
    defer allocator.free(default_name);

    var chosen_name: ?[]u8 = null;
    defer if (chosen_name) |n| allocator.free(n);
    var chosen_format: ?[]u8 = null;
    defer if (chosen_format) |f| allocator.free(f);
    var own_password: ?[]u8 = null;
    defer if (own_password) |p| zutil.freeSecret(allocator, p);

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
                const fm = normalizeFormat(std.mem.trim(u8, r.combo, " \t\r\n"));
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
    const final_name = try finishName(allocator, chosen_name.?, fmt_slice);
    defer allocator.free(final_name);

    // Pick non-clashing output path in folder
    try zutil.makePath(folder, 0o755);
    const out_final = blk: {
        const dfd = openDirFd(allocator, folder) catch {
            stderrPrint("md-archive create: cannot open folder '{s}'\n", .{folder});
            return 1;
        };
        defer _ = c.close(dfd);
        const nc = nonClashName(allocator, dfd, final_name) catch {
            stderrPrint("md-archive create: cannot choose output name\n", .{});
            return 1;
        };
        defer allocator.free(nc);
        break :blk try std.fmt.allocPrintSentinel(allocator, "{s}/{s}", .{ folder, nc }, 0);
    };
    defer allocator.free(out_final);

    // Collect items
    var oc = OwnedCreate{ .allocator = allocator };
    defer oc.deinit();
    for (files.items) |fpath| {
        const base = zutil.basename(fpath);
        if (base.len == 0) continue;
        collectPath(allocator, &oc, fpath, base) catch |e| {
            report(allocator, no_dialog, "Cannot add {s}: {s}", .{ fpath, @errorName(e) });
            return 1;
        };
    }
    if (oc.items.items.len == 0) {
        stderrPrint("md-archive create: no files to add\n", .{});
        return 1;
    }

    const pw_slice: ?[:0]u8 = if (own_password) |p| try allocator.dupeSentinel(u8, p, 0) else null;
    defer if (pw_slice) |p| zutil.freeSecret(allocator, p[0 .. p.len + 1]);

    const use_encrypt_headers = encrypt_headers and std.mem.eql(u8, fmt_slice, "7z");

    var progress: ?*dialog.Progress = null;
    if (!no_dialog) {
        progress = dialog.Progress.start(allocator, "Creating Archive", final_name);
    }
    defer if (progress) |p| p.finish();

    var cancel_flag: i32 = 0;
    var pctx = CreateProgressCtx{
        .progress = progress,
        .cancel_flag = &cancel_flag,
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
            _ = c.unlink(out_final.ptr);
            return 1;
        }
        report(allocator, no_dialog, "Failed to create archive: {s}", .{@errorName(e)});
        return 1;
    };
    if (progress) |p| p.setPercent(100);
    stdoutPrint("{s}\n", .{out_final});
    return 0;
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
        if (c.md7z_init() != c.MD7Z_OK) return error.OpenFailed;
        var i: u32 = 0;
        while (i < c.md7z_format_count()) : (i += 1) {
            stdoutPrint("{s}: {s}\n", .{ c.md7z_format_name(i), c.md7z_format_exts(i) });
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
}
