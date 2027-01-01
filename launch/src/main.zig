//! md-launch: one input for launching applications, math and web searches. Shows its window, does
//! what was chosen and exits. Started again while it is open, it closes that one instead.

const std = @import("std");
const aerogel = @import("aerogel");
const build_options = @import("build_options");
const shared = @import("md-shared");
const Sources = shared.launcher.Sources;

/// What was asked for on the command line, such as `@c`.
const Startup = struct {
    text: []const u8,

    pub const Command = union(enum) { query };

    pub fn start(_: *Startup, _: aerogel.CapabilityHost) !void {}
    pub fn stop(_: *Startup) void {}
    pub fn run(self: *Startup, _: Command) ![]const u8 {
        return self.text;
    }
};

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
        !std.mem.eql(u8, initial_query, "@s") and !std.mem.eql(u8, initial_query, "@ai")))
    {
        std.debug.print("usage: md-launch [--ui FOLDER] [@c|@f|@w|@t|@s|@ai]\n", .{});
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
    _ = try shared.desktop.singleInstance(arena, io, init.environ_map, "md-launch", .toggle) orelse return 0;

    var sources: Sources = undefined;
    try sources.init(arena, io, init.environ_map, "md-launch");
    var startup: Startup = .{ .text = initial_query };

    const app = try aerogel.App.init(init, .{
        .config = .{
            .appId = "md-launch",
            .appName = "md-launch",
            .fileServer = true,
            .port = aerogel.utils.freePort(io),
            .appDirectory = ui_dir,
            .builtinFs = .{ .roots = &Sources.roots },
            .permissions = .{
                .strictOrigin = true,
                .functions = Sources.functions ++ [_][]const u8{"startup.query"},
                .csp = "default-src 'self'; script-src 'self' 'wasm-unsafe-eval'; worker-src 'self' blob:; style-src 'self' 'unsafe-inline'; font-src 'self' data: blob:; img-src 'self' data: blob:; media-src 'self' blob:; connect-src 'self' ws://localhost:* ws://127.0.0.1:* http://localhost:* http://127.0.0.1:*;",
                // It starts programs, which would inherit the sandbox.
                .sandbox = .{ .enabled = false },
            },
        },
        .allow_embedded_package = build_options.production and ui_dir == null,
        .watch_ui = ui_dir != null,
        .default_installer = false,
        .capabilities = &(sources.capabilities() ++ [_]aerogel.Capability{.init("startup", &startup)}),
    });
    defer app.deinit();
    if (build_options.production and ui_dir == null and init.environ_map.get("AEROGEL_DEV_URL") == null and app.package == null) return error.MissingFrontendBundle;
    // The browser connects over loopback. Avoid gzipping each asset on every launch.
    app.server.?.compress_assets = false;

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
