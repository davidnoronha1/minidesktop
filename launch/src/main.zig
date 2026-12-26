//! md-launch: one input for launching applications, math and web searches. Shows its window, does
//! what was chosen and exits. Started again while it is open, it closes that one instead.

const std = @import("std");
const aerogel = @import("aerogel");
const build_options = @import("build_options");
const Apps = @import("apps.zig").Apps;
const host = @import("host.zig");

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    var ui_dir: ?[:0]const u8 = null;
    if (args.len > 1) {
        if (args.len != 3 or !std.mem.eql(u8, args[1], "--ui")) {
            std.debug.print("usage: md-launch [--ui FOLDER]\n", .{});
            return 2;
        }
        ui_dir = std.Io.Dir.cwd().realPathFileAlloc(io, args[2], arena) catch |err| {
            std.debug.print("md-launch: can't open {s}: {t}\n", .{ args[2], err });
            return 1;
        };
    } else if (!build_options.production and init.environ_map.get("AEROGEL_DEV_URL") == null) {
        const default_dir = build_options.dev_ui_dir orelse return error.MissingDevUiDir;
        ui_dir = std.Io.Dir.cwd().realPathFileAlloc(io, default_dir, arena) catch |err| {
            std.debug.print("md-launch: can't open {s}: {t}\n", .{ default_dir, err });
            return 1;
        };
    }

    // Held until the process ends.
    _ = try onlyInstance(arena, io, init.environ_map) orelse return 0;

    var apps = try Apps.init(arena, io, init.environ_map);
    var apps_cap: host.AppsCap = .{ .apps = &apps };
    var open_cap: host.OpenCap = .{};
    var files_cap: host.FilesCap = .{};
    var chat_cap: host.ChatCap = .{ .config_arena = arena };

    const app = try aerogel.App.init(init, .{
        .config = .{
            .appId = "md-launch",
            .appName = "md-launch",
            .fileServer = true,
            .port = aerogel.utils.freePort(io),
            .appDirectory = ui_dir,
            .builtinFs = .{ .roots = &.{.{ .path = "~", .access = .read }} },
            .permissions = .{
                .strictOrigin = true,
                .functions = &.{ "apps.list", "apps.icons", "apps.launch", "open.url", "fs_search", "fs_preview", "fs_open", "fs_revoke", "files.open", "chat.info", "chat.ask", "chat.open" },
                .csp = "default-src 'self'; script-src 'self' 'wasm-unsafe-eval'; worker-src 'self' blob:; style-src 'self' 'unsafe-inline'; font-src 'self' data: blob:; img-src 'self' data: blob:; media-src 'self' blob:; connect-src 'self' ws://localhost:* ws://127.0.0.1:* http://localhost:* http://127.0.0.1:*;",
                // It starts programs, which would inherit the sandbox.
                .sandbox = .{ .enabled = false },
            },
        },
        .allow_embedded_package = build_options.production and ui_dir == null,
        .watch_ui = ui_dir != null,
        .default_installer = false,
        .capabilities = &.{
            .init("apps", &apps_cap),
            .init("open", &open_cap),
            .init("files", &files_cap),
            .init("chat", &chat_cap),
        },
    });
    defer app.deinit();
    if (build_options.production and ui_dir == null and init.environ_map.get("AEROGEL_DEV_URL") == null and app.package == null) return error.MissingFrontendBundle;
    // The browser connects over loopback. Avoid gzipping each asset on every launch.
    app.server.?.compress_assets = false;

    // On the app's loop, while the window opens. If it fails, the page's `apps.list` says why.
    try app.tasks().?.post(&apps, loadApps);

    // Until the window closes, or SIGINT or SIGTERM.
    _ = try app.runDesktopWindow(init, .{
        .allow_fallback = true,
        .widget = .{
            .layer = .overlay,
            .anchor = &.{.top},
            .width = 1040,
            .height = 600,
            .margin = .{ .top = 120 },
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
