const std = @import("std");
const c = std.c;

extern "c" fn setsid() c_int;
extern "c" fn _exit(status: c_int) noreturn;
extern "c" fn execvp(file: [*:0]const u8, argv: [*:null]const ?[*:0]const u8) c_int;

/// Spawn a fixed argv detached from this process (no shell, no zombies).
/// Uses double-fork + setsid so the grandchild is reparented to init/subreaper.
pub fn spawnDetached(allocator: std.mem.Allocator, argv: []const []const u8) !void {
    if (argv.len == 0) return error.EmptyArgv;

    var c_argv = try allocator.alloc(?[*:0]const u8, argv.len + 1);
    var filled: usize = 0;
    defer {
        for (c_argv[0..filled]) |p| {
            if (p) |ptr| allocator.free(std.mem.span(ptr));
        }
        allocator.free(c_argv);
    }
    for (argv, 0..) |arg, i| {
        const z = try allocator.allocSentinel(u8, arg.len, 0);
        @memcpy(z, arg);
        c_argv[i] = z.ptr;
        filled += 1;
    }
    c_argv[argv.len] = null;

    const pid = c.fork();
    if (pid < 0) return error.ForkFailed;
    if (pid == 0) {
        _ = setsid();
        const gpid = c.fork();
        if (gpid != 0) _exit(0);

        const devnull = c.open("/dev/null", .{ .ACCMODE = .RDWR }, @as(c.mode_t, 0));
        if (devnull >= 0) {
            _ = c.dup2(devnull, 0);
            _ = c.dup2(devnull, 1);
            _ = c.dup2(devnull, 2);
            if (devnull > 2) _ = c.close(devnull);
        }

        const argv_ptr: [*:null]const ?[*:0]const u8 = @ptrCast(c_argv.ptr);
        _ = execvp(argv_ptr[0].?, argv_ptr);
        _exit(127);
    }

    var status: c_int = 0;
    while (c.waitpid(pid, &status, 0) < 0 and c.errno(-1) == .INTR) {}
}

/// Whether `name` is a program in $PATH.
pub fn exists(name: []const u8) bool {
    var dirs = std.mem.tokenizeScalar(u8, std.mem.span(c.getenv("PATH") orelse return false), ':');
    while (dirs.next()) |dir| {
        var buf: [512]u8 = undefined;
        const path = std.fmt.bufPrintSentinel(&buf, "{s}/{s}", .{ dir, name }, 0) catch continue;
        if (c.access(path, c.X_OK) == 0) return true;
    }
    return false;
}

/// Run a command and capture stdout (up to max_bytes). Returns owned slice.
pub fn runCapture(
    allocator: std.mem.Allocator,
    io: std.Io,
    argv: []const []const u8,
    max_bytes: usize,
) ![]u8 {
    const res = try std.process.run(allocator, io, .{
        .argv = argv,
        .stdout_limit = .limited(max_bytes),
        .stderr_limit = .limited(4096),
    });
    defer allocator.free(res.stderr);
    switch (res.term) {
        .exited => |code| if (code != 0) {
            allocator.free(res.stdout);
            return error.CommandFailed;
        },
        else => {
            allocator.free(res.stdout);
            return error.CommandFailed;
        },
    }
    return res.stdout;
}
