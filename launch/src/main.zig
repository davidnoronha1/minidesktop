//! md-launch: one input for launching applications, math and web searches. Shows its window, does
//! what was chosen and exits. Started again while it is open, it closes that one instead.

const std = @import("std");
const aerogel = @import("aerogel");
const build_options = @import("build_options");
const Apps = @import("md-shared").apps.Apps;
const host = @import("host.zig");
const ClipboardCap = @import("clipboard.zig").ClipboardCap;
const WindowsCap = @import("windows.zig").WindowsCap;
const TabsCap = @import("tabs.zig").TabsCap;

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    var ui_dir: ?[:0]const u8 = null;
    var next: usize = 1;
    if (args.len >= 3 and std.mem.eql(u8, args[1], "--ui")) {
        next = 3;
        ui_dir = std.Io.Dir.cwd().realPathFileAlloc(io, args[2], arena) catch |err| {
            std.debug.print("md-launch: can't open {s}: {t}\n", .{ args[2], err });
            return 1;
        };
    }
    const initial_query = if (args.len > next) args[next] else "";
    if (args.len > next + 1 or (args.len > next and
        !std.mem.eql(u8, initial_query, "@c") and !std.mem.eql(u8, initial_query, "@f") and
        !std.mem.eql(u8, initial_query, "@w") and !std.mem.eql(u8, initial_query, "@t") and
        !std.mem.eql(u8, initial_query, "@ai")))
    {
        std.debug.print("usage: md-launch [--ui FOLDER] [@c|@f|@w|@t|@ai]\n", .{});
        return 2;
    }
    if (ui_dir == null and !build_options.production and init.environ_map.get("AEROGEL_DEV_URL") == null) {
        const default_dir = build_options.dev_ui_dir orelse return error.MissingDevUiDir;
        ui_dir = std.Io.Dir.cwd().realPathFileAlloc(io, default_dir, arena) catch |err| {
            std.debug.print("md-launch: can't open {s}: {t}\n", .{ default_dir, err });
            return 1;
        };
    }

    // Held until the process ends.
    _ = try @import("md-shared").desktop.singleInstance(arena, io, init.environ_map, "md-launch", .toggle) orelse return 0;

    var apps = try Apps.init(arena, io, init.environ_map, "md-launch");
    apps.include = host.includeApplication;
    const roots = [_]aerogel.builtin_fs.Root{.{ .path = "~", .access = .read }};
    var files: @import("md-shared").Files = .{ .roots = &roots };
    var apps_cap: host.AppsCap = .{ .apps = &apps };
    var open_cap: host.OpenCap = .{ .apps = &apps };
    var clipboard: ClipboardCap = .{ .initial_query = initial_query };
    var windows_cap: WindowsCap = .{ .apps = &apps };
    var tabs_cap: TabsCap = .{};
    var chat_cap: host.ChatCap = .{};
    const provider = @import("md-shared").provider;
    var ai: @import("md-shared").chat.Capability = .{
        .load = provider.load,
        .instructions = provider.inline_system_prompt,
        .mode = .replace,
    };

    const app = try aerogel.App.init(init, .{
        .config = .{
            .appId = "md-launch",
            .appName = "md-launch",
            .fileServer = true,
            .port = aerogel.utils.freePort(io),
            .appDirectory = ui_dir,
            .builtinFs = .{ .roots = &roots },
            .permissions = .{
                .strictOrigin = true,
                .functions = &.{ "apps.list", "apps.icons", "apps.launch", "windows.list", "windows.icons", "windows.focus", "windows.close", "tabs.list", "tabs.focus", "tabs.close", "open.url", "fs_search", "fs_list", "fs_preview", "fs_open", "fs_revoke", "files.open", "files.thumbs", "ai.init", "ai.send", "ai.cancel", "chat.open", "clipboard.initial", "clipboard.list", "clipboard.preview", "clipboard.copy" },
                .csp = "default-src 'self'; script-src 'self' 'wasm-unsafe-eval'; worker-src 'self' blob:; style-src 'self' 'unsafe-inline'; font-src 'self' data: blob:; img-src 'self' data: blob:; media-src 'self' blob:; connect-src 'self' ws://localhost:* ws://127.0.0.1:* http://localhost:* http://127.0.0.1:*;",
                // It starts programs, which would inherit the sandbox.
                .sandbox = .{ .enabled = false },
            },
        },
        .allow_embedded_package = build_options.production and ui_dir == null,
        .watch_ui = ui_dir != null,
        .default_installer = false,
        .capabilities = &.{
            .init("files", &files),
            .init("apps", &apps_cap),
            .init("windows", &windows_cap),
            .init("tabs", &tabs_cap),
            .init("open", &open_cap),
            .init("ai", &ai),
            .init("chat", &chat_cap),
            .init("clipboard", &clipboard),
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
        .hub = true, // for tabs.zig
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
