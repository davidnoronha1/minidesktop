//! md-chat host: serves embedded UI, exposes `chat.init` / `chat.send` via
//! aerogel's compiled-in Zig Capability (returning JSON), and streams reply
//! events (`chat.delta`, `chat.done`, `chat.error`) over `bridge.outbox`.

const std = @import("std");
const aerogel = @import("aerogel");
const build_options = @import("build_options");
const provider_mod = @import("md-shared").provider;

const assets: []const aerogel.Asset = if (build_options.production) &.{
    .{ .path = "index.html", .bytes = @embedFile("chat_html") },
    .{ .path = "app.js", .bytes = @embedFile("chat_js") },
    .{ .path = "app.css", .bytes = @embedFile("chat_css") },
} else &.{};

pub const Options = struct {
    prompt: ?[]const u8 = null,
    handoff_path: ?[]const u8 = null,
    ui_dir: ?[]const u8 = null,
};

const Handoff = struct {
    prompt: ?[]const u8 = null,
    answer: ?[]const u8 = null,
};

pub fn run(init: std.process.Init, opts: Options) !u8 {
    const arena = init.arena.allocator();
    const cfg = try provider_mod.load(arena, init.io, init.environ_map);

    var initial_prompt = opts.prompt;
    var initial_answer: ?[]const u8 = null;

    if (opts.handoff_path) |hpath| {
        if (std.Io.Dir.cwd().readFileAlloc(init.io, hpath, arena, .limited(2 * 1024 * 1024))) |data| {
            std.Io.Dir.cwd().deleteFile(init.io, hpath) catch {};
            if (std.json.parseFromSliceLeaky(Handoff, arena, data, .{ .ignore_unknown_fields = true })) |h| {
                if (h.prompt) |p| initial_prompt = p;
                if (h.answer) |a| initial_answer = a;
            } else |_| {}
        } else |_| {}
    }

    var cap: @import("md-shared").chat.Capability = .{
        .instructions = provider_mod.system_prompt,
        .provider = cfg,
        .initial_prompt = initial_prompt,
        .initial_answer = initial_answer,
    };
    var ui_dir: ?[:0]const u8 = null;
    if (opts.ui_dir) |dir| {
        ui_dir = std.Io.Dir.cwd().realPathFileAlloc(init.io, dir, arena) catch |err| {
            std.debug.print("md-chat: can't open {s}: {t}\n", .{ dir, err });
            return 1;
        };
    } else if (!build_options.production and init.environ_map.get("AEROGEL_DEV_URL") == null) {
        const default_dir = build_options.dev_ui_dir orelse return error.MissingDevUiDir;
        ui_dir = std.Io.Dir.cwd().realPathFileAlloc(init.io, default_dir, arena) catch |err| {
            std.debug.print("md-chat: can't open {s}: {t}\n", .{ default_dir, err });
            return 1;
        };
    }

    const app = try aerogel.App.init(init, .{
        .config = .{
            .appId = "md-chat",
            .appName = "md-chat",
            .port = aerogel.utils.freePort(init.io),
            .fileServer = true,
            .appDirectory = ui_dir,
            .permissions = .{
                .strictOrigin = true,
                .functions = &.{ "chat.init", "chat.send", "chat.cancel" },
                .csp = "default-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data: https:; font-src 'self' data:; connect-src 'self' ws://localhost:* ws://127.0.0.1:* http://localhost:* http://127.0.0.1:*;",
                .sandbox = .{ .enabled = false },
            },
        },
        .assets = if (ui_dir == null) assets else null,
        .watch_ui = ui_dir != null,
        .allow_embedded_package = false,
        .default_installer = false,
        .capabilities = &.{.init("chat", &cap)},
    });
    defer app.deinit();

    _ = try app.runDesktopWindow(init, .{});
    return 0;
}
