//! md-layer-proxy entry point.
//!
//! Usage: md-layer-proxy [--config FILE] [--log] -- COMMAND ARGS...
//!
//! Forks the proxy loop into a child process and execs COMMAND in the original
//! process so COMMAND keeps the caller's PID, signals, exit status, and all
//! inherited file descriptors (such as aerogel's --remote-debugging-pipe).
//! The proxy closes all inherited FDs it does not own so the remote end sees
//! EOF when COMMAND exits.

const std = @import("std");
const linux = std.os.linux;
const config_mod = @import("config.zig");
const io = @import("io.zig");

const usage =
    \\Usage: md-layer-proxy [--config FILE] [--log] -- COMMAND ARGS...
    \\
    \\Options:
    \\  --config FILE   Widget rules (JSON, see README.md)
    \\  --log           Log proxy activity and translations to stderr
    \\  -h, --help      Show this help
    \\
;

fn getEnv(envp: [*:null]const ?[*:0]const u8, key: []const u8) ?[]const u8 {
    var i: usize = 0;
    while (envp[i]) |entry_z| : (i += 1) {
        const entry = std.mem.span(entry_z);
        if (entry.len > key.len and std.mem.startsWith(u8, entry, key) and entry[key.len] == '=') {
            return entry[key.len + 1 ..];
        }
    }
    return null;
}

fn readWholeFile(alloc: std.mem.Allocator, path: []const u8) ![]u8 {
    const path_z = try alloc.dupeSentinel(u8, path, 0);
    defer alloc.free(path_z);

    const open_rc = linux.open(path_z.ptr, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (linux.errno(open_rc) != .SUCCESS) return error.OpenFailed;
    const fd: linux.fd_t = @intCast(open_rc);
    defer _ = linux.close(fd);

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    var buf: [4096]u8 = undefined;
    while (true) {
        const rc = linux.read(fd, &buf, buf.len);
        switch (linux.errno(rc)) {
            .INTR => continue,
            .SUCCESS => {
                if (rc == 0) break;
                try out.appendSlice(alloc, buf[0..rc]);
                if (out.items.len > 4 * 1024 * 1024) return error.ConfigTooLarge;
            },
            else => return error.ReadFailed,
        }
    }
    return out.toOwnedSlice(alloc);
}

fn buildEnvWithDisplay(
    alloc: std.mem.Allocator,
    envp: [*:null]const ?[*:0]const u8,
    display_name: []const u8,
) ![*:null]const ?[*:0]const u8 {
    const new_entry = try std.fmt.allocPrintSentinel(alloc, "WAYLAND_DISPLAY={s}", .{display_name}, 0);
    var list: std.ArrayList(?[*:0]const u8) = .empty;
    var replaced = false;
    var i: usize = 0;
    while (envp[i]) |entry_z| : (i += 1) {
        const entry = std.mem.span(entry_z);
        if (std.mem.startsWith(u8, entry, "WAYLAND_DISPLAY=")) {
            try list.append(alloc, new_entry.ptr);
            replaced = true;
        } else {
            try list.append(alloc, entry_z);
        }
    }
    if (!replaced) {
        try list.append(alloc, new_entry.ptr);
    }
    const slice = try list.toOwnedSliceSentinel(alloc, null);
    return slice.ptr;
}

fn execCommandInPath(
    alloc: std.mem.Allocator,
    cmd_argv: [*:null]const ?[*:0]const u8,
    envp: [*:null]const ?[*:0]const u8,
) noreturn {
    const cmd_z = cmd_argv[0].?;
    const cmd = std.mem.span(cmd_z);
    if (std.mem.indexOfScalar(u8, cmd, '/') != null) {
        const rc = linux.execve(cmd_z, cmd_argv, envp);
        const e = linux.errno(rc);
        io.logStderrFmt("execve '{s}' failed: {s}", .{ cmd, @tagName(e) });
        linux.exit(if (e == .ACCES) 126 else 127);
    }

    const path_env = getEnv(envp, "PATH") orelse "/bin:/usr/bin";
    var saw_eacces = false;
    var it = std.mem.splitScalar(u8, path_env, ':');
    while (it.next()) |dir_raw| {
        const dir = if (dir_raw.len == 0) "." else dir_raw;
        const candidate = std.fmt.allocPrintSentinel(alloc, "{s}/{s}", .{ dir, cmd }, 0) catch continue;
        const rc = linux.execve(candidate.ptr, cmd_argv, envp);
        const e = linux.errno(rc);
        if (e == .ACCES) {
            saw_eacces = true;
        } else if (e != .NOENT and e != .NOTDIR) {
            io.logStderrFmt("execve '{s}' failed: {s}", .{ candidate, @tagName(e) });
            linux.exit(126);
        }
    }
    io.logStderrFmt("command not found: {s}", .{cmd});
    linux.exit(if (saw_eacces) 126 else 127);
}

fn redirectFdToDevNull(target_fd: linux.fd_t) void {
    const rc = linux.open("/dev/null", .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) {
        _ = linux.close(target_fd);
        return;
    }
    const null_fd: linux.fd_t = @intCast(rc);
    if (null_fd != target_fd) {
        _ = linux.dup2(null_fd, target_fd);
        _ = linux.close(null_fd);
    }
}

/// Close every open file descriptor >= 3 except those listed in `keep`.
fn closeUnownedFds(keep_in: []const linux.fd_t) void {
    var keep: [8]linux.fd_t = undefined;
    var n: usize = 0;
    for (keep_in) |fd| {
        if (fd >= 3 and n < keep.len) {
            keep[n] = fd;
            n += 1;
        }
    }
    std.mem.sort(linux.fd_t, keep[0..n], {}, std.sort.asc(linux.fd_t));

    const max_fd: linux.fd_t = std.math.maxInt(i32);
    var first: linux.fd_t = 3;
    for (keep[0..n]) |fd| {
        if (fd > first) {
            _ = linux.close_range(first, fd - 1, .{ .UNSHARE = false, .CLOEXEC = false });
        }
        if (fd >= first) {
            first = fd + 1;
        }
    }
    if (first < max_fd) {
        _ = linux.close_range(first, max_fd, .{ .UNSHARE = false, .CLOEXEC = false });
    }
}

fn ensureCloexec(fd: linux.fd_t) void {
    if (fd < 0) return;
    _ = linux.fcntl(fd, linux.F.SETFD, linux.FD_CLOEXEC);
}

pub fn main(init: std.process.Init.Minimal) void {
    const alloc = std.heap.page_allocator;

    const argv_vec = init.args.vector;
    const envp = init.environ.block.slice.ptr;

    var config_path: ?[]const u8 = null;
    var log_enabled = false;
    var record_dir: ?[]const u8 = null;
    var cmd_idx: ?usize = null;

    var i: usize = 1;
    while (i < argv_vec.len) : (i += 1) {
        const arg = std.mem.span(argv_vec[i]);
        if (std.mem.eql(u8, arg, "--")) {
            cmd_idx = i + 1;
            break;
        } else if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) {
            io.writeAllFd(2, usage);
            linux.exit(0);
        } else if (std.mem.eql(u8, arg, "--log")) {
            log_enabled = true;
        } else if (std.mem.eql(u8, arg, "--config")) {
            i += 1;
            if (i >= argv_vec.len) {
                io.logStderr("--config requires a path");
                linux.exit(2);
            }
            config_path = std.mem.span(argv_vec[i]);
        } else if (std.mem.eql(u8, arg, "--record")) {
            // Hidden option for capturing raw Wayland binary test fixtures.
            i += 1;
            if (i >= argv_vec.len) {
                io.logStderr("--record requires a directory");
                linux.exit(2);
            }
            record_dir = std.mem.span(argv_vec[i]);
        } else {
            io.logStderrFmt("unknown option: {s}", .{arg});
            io.writeAllFd(2, usage);
            linux.exit(2);
        }
    }

    const start_idx = cmd_idx orelse {
        io.writeAllFd(2, usage);
        linux.exit(2);
    };
    if (start_idx >= argv_vec.len) {
        io.writeAllFd(2, usage);
        linux.exit(2);
    }

    const runtime_dir = getEnv(envp, "XDG_RUNTIME_DIR") orelse {
        io.logStderr("XDG_RUNTIME_DIR is not set");
        linux.exit(1);
    };
    const orig_display = getEnv(envp, "WAYLAND_DISPLAY") orelse {
        io.logStderr("WAYLAND_DISPLAY is not set");
        linux.exit(1);
    };

    var upstream_path_buf: [256]u8 = undefined;
    const upstream_path = if (std.mem.startsWith(u8, orig_display, "/"))
        orig_display
    else
        std.fmt.bufPrint(&upstream_path_buf, "{s}/{s}", .{ runtime_dir, orig_display }) catch {
            io.logStderr("upstream WAYLAND_DISPLAY path too long");
            linux.exit(1);
        };

    var cfg = if (config_path) |cp| blk: {
        const text = readWholeFile(alloc, cp) catch |err| {
            io.logStderrFmt("failed to read config '{s}': {s}", .{ cp, @errorName(err) });
            linux.exit(1);
        };
        defer alloc.free(text);
        var err_buf: config_mod.Config.ErrBuf = .{};
        break :blk config_mod.Config.parseWithError(alloc, text, &err_buf) catch |err| {
            if (err_buf.len > 0) {
                io.logStderrFmt("failed to parse config '{s}': {s}", .{ cp, err_buf.slice() });
            } else {
                io.logStderrFmt("failed to parse config '{s}': {s}", .{ cp, @errorName(err) });
            }
            linux.exit(1);
        };
    } else config_mod.Config.empty(alloc);
    defer cfg.deinit();

    // Verify upstream is reachable before creating the proxy socket? No, keep
    // startup fast; upstream connects happen per client and are logged.

    const listen = io.createListenSocket(runtime_dir) catch |err| {
        io.logStderrFmt("failed to create listening socket in '{s}': {s}", .{ runtime_dir, @errorName(err) });
        linux.exit(1);
    };

    const cmd_pid: linux.pid_t = linux.getpid();
    var pidfd: linux.fd_t = -1;
    const pidfd_rc = linux.pidfd_open(cmd_pid, 0);
    if (linux.errno(pidfd_rc) == .SUCCESS) {
        pidfd = @intCast(pidfd_rc);
        ensureCloexec(pidfd);
    }

    const fork_rc = linux.fork();
    const fork_e = linux.errno(fork_rc);
    if (fork_e != .SUCCESS) {
        io.logStderrFmt("fork failed: {s}", .{@tagName(fork_e)});
        listen.cleanupFiles();
        listen.close();
        if (pidfd >= 0) _ = linux.close(pidfd);
        linux.exit(1);
    }

    if (fork_rc == 0) {
        // Child: run the proxy loop.
        _ = linux.setsid();

        // Do not hold stdin/stdout (or any extra inherited FDs like 3 & 4) open.
        redirectFdToDevNull(0);
        redirectFdToDevNull(1);
        const keep = [_]linux.fd_t{ listen.listen_fd, listen.lock_fd, pidfd };
        closeUnownedFds(&keep);

        io.runProxy(alloc, .{
            .listen = &listen,
            .upstream_path = upstream_path,
            .config = &cfg,
            .pidfd = pidfd,
            .cmd_pid = cmd_pid,
            .log = log_enabled,
            .record_dir = record_dir,
        });
        linux.exit(0);
    }

    // Parent: keep original PID and all inherited FDs, update WAYLAND_DISPLAY, exec COMMAND.
    listen.close();
    if (pidfd >= 0) _ = linux.close(pidfd);

    const new_envp = buildEnvWithDisplay(alloc, envp, listen.displayName()) catch {
        io.logStderr("out of memory building environment");
        linux.exit(1);
    };
    const cmd_argv: [*:null]const ?[*:0]const u8 = @ptrCast(argv_vec[start_idx..].ptr);
    execCommandInPath(alloc, cmd_argv, new_envp);
}
