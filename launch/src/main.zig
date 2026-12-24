//! md-launch: one input for launching applications, math and web searches. Shows its window, does
//! what was chosen and exits. Started again while it is open, it closes that one instead.

const std = @import("std");
const aerogel = @import("aerogel");
const Apps = @import("apps.zig").Apps;
const Host = @import("host.zig").Host;

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    if ((try init.minimal.args.toSlice(arena)).len > 1) {
        std.debug.print("md-launch takes no arguments\n", .{});
        return 1;
    }

    // Held until the process ends.
    _ = try onlyInstance(arena, io, init.environ_map) orelse return 0;

    var apps = try Apps.init(arena, io, init.environ_map);
    const app = try aerogel.App.init(init, .{
        .config = .{
            .appId = "md-launch",
            .appName = "md-launch",
            .fileServer = true,
            .port = aerogel.utils.freePort(io),
            .appDirectory = ".",
            .permissions = .{
                .strictOrigin = true,
                .functions = &.{},
                .csp = "default-src 'self'; style-src 'self' 'unsafe-inline'; font-src 'self' data:; img-src 'self' data:;",
                // It starts programs, which would inherit the sandbox.
                .sandbox = .{ .enabled = false },
            },
        },
        .allow_embedded_package = false,
        .default_installer = false,
    });
    defer app.deinit();

    var random: [16]u8 = undefined;
    io.random(&random);
    const server = app.server.?;
    var host: Host = .{ .apps = &apps, .server = server, .token = std.fmt.bytesToHex(random, .lower) };
    // Ahead of the file server.
    try server.useFirst(&host, Host.middleware);

    // On the app's loop, while the window opens. If it fails, the page's `apps.list` says why.
    try app.tasks().?.post(&apps, loadApps);

    // Until the window closes, or SIGINT or SIGTERM.
    _ = try app.runDesktopWindow(init, .{
        .token = &host.token,
        .allow_fallback = true,
        .widget = .{
            .layer = .overlay,
            .anchor = &.{.top},
            .width = 640,
            .height = 440,
            .margin = .{ .top = 160 },
            .keyboard = .exclusive,
            .transparent = true,
        },
    });
    return 0;
}

fn loadApps(apps: *Apps) void {
    apps.load() catch {};
}

/// The locked file that shows md-launch is open, or null after asking the one that is to close.
fn onlyInstance(arena: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map) !?std.Io.File {
    const path = try std.fs.path.join(arena, &.{ env.get("XDG_RUNTIME_DIR") orelse return error.NoRuntimeDir, "md-launch.pid" });
    const file = try std.Io.Dir.cwd().createFile(io, path, .{ .read = true, .truncate = false, .permissions = .fromMode(0o600) });
    var buf: [16]u8 = undefined;
    if (!try file.tryLock(io, .exclusive)) {
        defer file.close(io);
        // Whoever holds the lock is alive, so the number is its own. Empty: it has only just started.
        const text = buf[0..try file.readPositionalAll(io, &buf, 0)];
        const pid = std.fmt.parseInt(std.posix.pid_t, text, 10) catch return null;
        if (pid > 1) std.posix.kill(pid, .TERM) catch {};
        return null;
    }
    try file.setLength(io, 0);
    try file.writePositionalAll(io, try std.fmt.bufPrint(&buf, "{d}", .{std.c.getpid()}), 0);
    return file;
}
