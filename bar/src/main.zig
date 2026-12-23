const std = @import("std");
const Allocator = std.mem.Allocator;
const aerogel = @import("aerogel");
const sysinfo = @import("sysinfo");

const state_mod = @import("state.zig");
const niri_mod = @import("niri.zig");
const icons_mod = @import("icons.zig");
const proxy_cfg = @import("proxy_cfg.zig");
const spawn_mod = sysinfo.spawn;
const tray_mod = @import("tray.zig");
const live_mod = @import("live.zig");

const bar_html = @embedFile("ui/bar.html");

const js_mime = "text/javascript; charset=utf-8";
const css_mime = "text/css; charset=utf-8";
const font_mime = "font/woff2";
const Asset = struct { path: []const u8, mime: []const u8, body: []const u8 };

const assets = [_]Asset{
    .{ .path = "/bar.js", .mime = js_mime, .body = @embedFile("ui/bar.js") },
    .{ .path = "/bar.css", .mime = css_mime, .body = @embedFile("ui/bar.css") },
    .{ .path = "/panel.js", .mime = js_mime, .body = @embedFile("ui/panel.js") },
    .{ .path = "/panel.css", .mime = css_mime, .body = @embedFile("ui/panel.css") },
    .{ .path = "/popout.js", .mime = js_mime, .body = @embedFile("ui/popout.js") },
    .{ .path = "/stats.js", .mime = js_mime, .body = @embedFile("ui/stats.js") },
    .{ .path = "/fonts.css", .mime = css_mime, .body = @embedFile("ui/fonts.css") },
    .{ .path = "/gohu-14.woff2", .mime = font_mime, .body = @embedFile("ui/fonts/gohu-14.woff2") },
    .{ .path = "/siji.woff2", .mime = font_mime, .body = @embedFile("ui/fonts/siji.woff2") },
    .{ .path = "/common.js", .mime = js_mime, .body = @embedFile("ui/common.js") },
    .{ .path = "/ui/index.js", .mime = js_mime, .body = @embedFile("ui_index") },
    .{ .path = "/ui/signals.js", .mime = js_mime, .body = @embedFile("ui_signals") },
    .{ .path = "/ui/vendor/preact.mjs", .mime = js_mime, .body = @embedFile("ui_preact") },
    .{ .path = "/ui/vendor/hooks.mjs", .mime = js_mime, .body = @embedFile("ui_hooks") },
    .{ .path = "/ui/vendor/htm.mjs", .mime = js_mime, .body = @embedFile("ui_htm") },
    .{ .path = "/ui/vendor/signals.mjs", .mime = js_mime, .body = @embedFile("ui_signals_mjs") },
    .{ .path = "/ui/vendor/signals-core.mjs", .mime = js_mime, .body = @embedFile("ui_signals_core_mjs") },
};

/// The page's actions on a tray item.
const tray_actions = std.StaticStringMap(tray_mod.Kind).initComptime(.{
    .{ "tray-activate", .activate },
    .{ "tray-secondary", .secondary },
    .{ "tray-menu", .menu },
    .{ "tray-scroll", .scroll },
});

const BarHost = struct {
    allocator: Allocator,
    io: std.Io,
    app: *aerogel.App,
    store: *state_mod.Store,
    niri_socket: ?[]const u8,
    tray: ?*tray_mod.Tray = null,
    system: *sysinfo.System,
    /// From `--ui`: where to look for page files before using the built-in ones.
    ui_dir: ?[]const u8 = null,

    rpc_token: [32]u8,
    /// md-layer-proxy's control socket for the bar.
    control_path: []const u8,

    fn file(self: *const BarHost, arena: Allocator, path: []const u8, built_in: []const u8) []const u8 {
        const dir = self.ui_dir orelse return built_in;
        return live_mod.read(arena, self.io, dir, path) orelse built_in;
    }

    fn originAllowed(self: *const BarHost, origin_val: ?[]const u8) bool {
        const expected = self.app.origin orelse return false;
        const orig = origin_val orelse return true;
        const localhost = "http://localhost:";
        const loopback = "http://127.0.0.1:";
        return std.ascii.eqlIgnoreCase(orig, expected) or
            (std.mem.startsWith(u8, expected, localhost) and std.mem.startsWith(u8, orig, loopback) and
                std.mem.eql(u8, expected[localhost.len..], orig[loopback.len..])) or
            (std.mem.startsWith(u8, expected, loopback) and std.mem.startsWith(u8, orig, localhost) and
                std.mem.eql(u8, expected[loopback.len..], orig[localhost.len..]));
    }

    fn niriAction(self: *const BarHost, action: anytype) !void {
        try niri_mod.sendAction(self.io, self.niri_socket orelse return error.NoNiri, action);
    }

    fn tokenMatches(self: *const BarHost, candidate: []const u8) bool {
        if (candidate.len != self.rpc_token.len) return false;
        return std.crypto.timing_safe.eql([32]u8, self.rpc_token, candidate[0..32].*);
    }

    /// Add the RPC token and the bridge shim to a page. Everything lives in `arena`.
    fn buildHtml(self: *BarHost, arena: Allocator, template: []const u8) ![]u8 {
        const needle = "<head>";
        const pos = (std.mem.indexOf(u8, template, needle) orelse return error.NoHead) + needle.len;
        const with_meta = try std.fmt.allocPrint(
            arena,
            "{s}<meta name=\"md-bar-token\" content=\"{s}\">{s}",
            .{ template[0..pos], &self.rpc_token, template[pos..] },
        );
        const injected = try self.app.server.?.injectShim(with_meta);
        defer self.allocator.free(injected);
        return arena.dupe(u8, injected);
    }

    /// The page showing or hiding a panel: tell md-layer-proxy how tall the bar's surface is,
    /// whether it may take the keyboard, and where the panel takes input.
    fn resizeSurface(self: *BarHost, obj: std.json.ObjectMap) !void {
        var values: [6]u32 = undefined;
        var count: usize = 0;
        for ([_][]const u8{ "height", "keyboard", "x", "y", "w", "h" }) |key| {
            const value = obj.get(key) orelse break;
            if (value != .integer) return error.InvalidAction;
            values[count] = std.math.cast(u32, value.integer) orelse return error.InvalidAction;
            count += 1;
        }
        var buf: [128]u8 = undefined;
        const message = switch (count) {
            2 => try std.fmt.bufPrint(&buf, "{d} {d}", .{ values[0], values[1] }),
            6 => try std.fmt.bufPrint(&buf, "{d} {d} {d} {d} {d} {d}", .{ values[0], values[1], values[2], values[3], values[4], values[5] }),
            else => return error.InvalidAction,
        };
        proxy_cfg.sendControl(self.control_path, message);
    }

    fn handleAction(self: *BarHost, arena: Allocator, body: []const u8) !void {
        const parsed = std.json.parseFromSliceLeaky(std.json.Value, arena, body, .{}) catch return error.InvalidJson;
        if (parsed != .object) return error.InvalidJson;
        const obj = parsed.object;
        const act_val = obj.get("action") orelse return error.InvalidJson;
        if (act_val != .string) return error.InvalidJson;
        const act = act_val.string;

        const id_val = obj.get("id");
        const id_u64: ?u64 = if (id_val) |v| switch (v) {
            .integer => |n| if (n >= 0) @intCast(n) else null,
            else => null,
        } else null;
        const id_str: ?[]const u8 = if (id_val) |v| switch (v) {
            .string => |s| s,
            else => null,
        } else null;
        const delta: i32 = if (obj.get("delta")) |v| switch (v) {
            .integer => |n| std.math.cast(i32, n) orelse 0,
            else => 0,
        } else 0;

        if (std.mem.eql(u8, act, "launcher")) {
            spawn_mod.spawnDetached(self.allocator, &.{"fuzzel"}) catch {};
        } else if (std.mem.eql(u8, act, "overview")) {
            self.niriAction(.{ .ToggleOverview = niri_mod.NoArgs{} }) catch {
                spawn_mod.spawnDetached(self.allocator, &.{ "niri", "msg", "action", "toggle-overview" }) catch {};
            };
        } else if (std.mem.eql(u8, act, "power")) {
            spawn_mod.spawnDetached(self.allocator, &.{ "wlogout", "-b", "5" }) catch {};
        } else if (std.mem.eql(u8, act, "system")) {
            const command = obj.get("command") orelse return error.InvalidAction;
            try self.system.run(try std.json.parseFromValueLeaky(sysinfo.Command, arena, command, .{}));
        } else if (std.mem.eql(u8, act, "surface")) {
            try self.resizeSurface(obj);
        } else if (std.mem.eql(u8, act, "workspace")) {
            const id = id_u64 orelse return error.InvalidAction;
            self.niriAction(.{ .FocusWorkspace = .{ .reference = .{ .Id = id } } }) catch {};
        } else if (std.mem.eql(u8, act, "window-activate")) {
            const id = id_u64 orelse return error.InvalidAction;
            self.niriAction(.{ .FocusWindow = .{ .id = id } }) catch {};
        } else if (std.mem.eql(u8, act, "window-close")) {
            const id = id_u64 orelse return error.InvalidAction;
            self.niriAction(.{ .CloseWindow = .{ .id = id } }) catch {};
        } else if (std.mem.eql(u8, act, "window-maximize")) {
            const id = id_u64 orelse return error.InvalidAction;
            // MaximizeColumn acts on the focused one.
            self.niriAction(.{ .FocusWindow = .{ .id = id } }) catch return;
            self.niriAction(.{ .MaximizeColumn = niri_mod.NoArgs{} }) catch {};
        } else if (tray_actions.get(act)) |kind| {
            if (self.tray) |tr| {
                if (id_str) |sid| tray_mod.action(tr, kind, sid, delta);
            }
        } else if (std.mem.eql(u8, act, "tray-menu-close")) {
            if (self.tray) |tr| tray_mod.action(tr, .menu_close, "", 0);
        } else if (std.mem.eql(u8, act, "tray-menu-click")) {
            const menu = obj.get("menu") orelse return error.InvalidAction;
            if (menu != .integer) return error.InvalidAction;
            const menu_id = std.math.cast(i32, menu.integer) orelse return error.InvalidAction;
            if (self.tray) |tr| {
                if (id_str) |sid| tray_mod.click(tr, sid, menu_id, niri_mod.getStr(obj, "path") orelse return error.InvalidAction);
            }
        } else {
            return error.UnknownAction;
        }
    }

    fn middleware(
        ctx: ?*anyopaque,
        req: *aerogel.Request,
        res: *aerogel.Response,
        _: *const aerogel.Next,
    ) anyerror!void {
        const self: *BarHost = @ptrCast(@alignCast(ctx.?));

        const page = std.mem.eql(u8, req.path, "/md-bar.html") or
            std.mem.eql(u8, req.path, "/") or
            std.mem.eql(u8, req.path, "/index.html");
        if (page and (std.mem.eql(u8, req.method, "GET") or std.mem.eql(u8, req.method, "HEAD"))) {
            const html = try self.buildHtml(req.arena, self.file(req.arena, "/bar.html", bar_html));
            try self.app.server.?.sendWithSecurityHeaders(res, "text/html; charset=utf-8", html, null);
            return;
        }

        if (std.mem.eql(u8, req.method, "GET")) {
            for (assets) |asset| {
                if (std.mem.eql(u8, req.path, asset.path)) {
                    try self.app.server.?.sendWithSecurityHeaders(res, asset.mime, self.file(req.arena, asset.path, asset.body), null);
                    return;
                }
            }
        }

        // Nothing is served from disk: without this, aerogel's file server would expose the
        // directory md-bar was started from.
        if (!std.mem.startsWith(u8, req.path, "/_md/")) {
            try res.notFound("not found");
            return;
        }

        if (!self.originAllowed(req.header("Origin"))) {
            try res.send(403, "text/plain; charset=utf-8", "forbidden");
            return;
        }

        if (!self.tokenMatches(req.header("X-MD-Token") orelse "")) {
            try res.send(403, "text/plain; charset=utf-8", "invalid token");
            return;
        }

        if (std.mem.eql(u8, req.path, "/_md/state") and std.mem.eql(u8, req.method, "GET")) {
            const body = try self.store.fullStateJson(req.arena);
            try res.send(200, "application/json", body);
            return;
        }
        if (std.mem.eql(u8, req.path, "/_md/action") and std.mem.eql(u8, req.method, "POST")) {
            self.handleAction(req.arena, req.body) catch {
                try res.send(400, "text/plain; charset=utf-8", "invalid action");
                return;
            };
            try res.send(200, "application/json", "{\"ok\":true}");
            return;
        }

        try res.notFound("not found");
    }
};

fn pushPatch(ctx: ?*anyopaque, patch_json: []const u8) void {
    const app: *aerogel.App = @ptrCast(@alignCast(ctx.?));
    if (app.bridge) |br| {
        br.enqueueMessage("md-bar", patch_json);
    }
}

/// Each of sysinfo's topics is a key of the page's state.
fn onSystemEvent(ctx: ?*anyopaque, event: sysinfo.Event) void {
    const store: *state_mod.Store = @ptrCast(@alignCast(ctx.?));
    switch (event) {
        inline else => |value, topic| store.set(@field(state_mod.Key, @tagName(topic)), value) catch {},
    }
}

fn reloadPages(ctx: ?*anyopaque) void {
    const app: *aerogel.App = @ptrCast(@alignCast(ctx.?));
    if (app.bridge) |br| br.enqueueMessage("md-bar-reload", "");
}

fn onTrayChange(ctx: ?*anyopaque) void {
    const store: *state_mod.Store = @ptrCast(@alignCast(ctx.?));
    store.markTrayDirty();
}

fn writeTrayJson(ctx: *anyopaque, s: *std.json.Stringify) anyerror!void {
    const tray: *tray_mod.Tray = @ptrCast(@alignCast(ctx));
    try tray_mod.writeJson(tray, s);
}

fn writeErr(msg: []const u8) void {
    std.debug.print("md-bar: {s}\n", .{msg});
}

/// Set once the app's loop has stopped, so `openWindow` closes the bar's control
/// connection (and therefore its daemon window).
var stop_flag: std.atomic.Value(bool) = .init(false);

/// The bar's window in the shared daemon.
const Window = struct {
    init: std.process.Init,
    app: *aerogel.App,
    options: aerogel.client.WindowOptions,
    failed: bool = false,

    fn run(self: *Window) void {
        defer self.app.requestStop();
        _ = aerogel.client.openWindow(self.init, self.options) catch |err| {
            self.failed = true;
            switch (err) {
                error.DaemonBrowserWrapperMismatch => writeErr(
                    "an aerogel daemon is already running without the matching md-layer-proxy wrapper; run 'aerogel daemon shutdown' and retry",
                ),
                error.DaemonStartTimeout => writeErr("timed out waiting for aerogel daemon to start"),
                error.DaemonBinaryNotFound => writeErr("aerogel daemon binary not found (set AEROGEL_DAEMON or add aerogel-prod to PATH)"),
                else => {
                    var buf: [256]u8 = undefined;
                    const msg = std.fmt.bufPrint(&buf, "failed to open bar window via aerogel daemon: {s}", .{@errorName(err)}) catch "failed to open bar window via aerogel daemon";
                    writeErr(msg);
                },
            }
        };
    }
};

pub fn main(init: std.process.Init) u8 {
    const allocator = init.gpa;
    const io = init.io;
    const env = init.environ_map;

    var ui_dir: ?[]const u8 = null;
    var args = init.minimal.args.iterate();
    _ = args.next();
    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--ui")) {
            ui_dir = args.next() orelse {
                writeErr("--ui needs a folder");
                return 2;
            };
        } else {
            writeErr("usage: md-bar [--ui FOLDER]");
            return 2;
        }
    }

    const app_id = env.get("MD_BAR_APP_ID") orelse proxy_cfg.default_app_id;

    const proxy_path = proxy_cfg.findProxy(allocator, io, env) catch {
        writeErr("md-layer-proxy not found (set MD_BAR_PROXY or install to ~/.local/bin)");
        return 1;
    };
    defer allocator.free(proxy_path);

    // Written to a stable path under aerogel's data folder and kept on exit
    // because the shared daemon outlives md-bar.
    const control_path = proxy_cfg.controlPath(allocator, env) catch {
        writeErr("out of memory");
        return 1;
    };
    defer allocator.free(control_path);

    const cfg_path = proxy_cfg.writeConfig(allocator, io, env, app_id, control_path) catch {
        writeErr("failed to write md-layer-proxy config file");
        return 1;
    };
    defer allocator.free(cfg_path);

    const wrapper = proxy_cfg.formatBrowserWrapper(allocator, proxy_path, cfg_path) catch {
        writeErr("failed to format browser_wrapper");
        return 1;
    };
    defer allocator.free(wrapper);

    const port = aerogel.utils.freePort(io);

    const app = aerogel.App.init(init, .{
        .config = .{
            .appId = "md-bar",
            .appName = "md-bar",
            .fileServer = true,
            .port = port,
            .appDirectory = ".",
            .launchBrowser = false,
            .browser = "chrome",
            .permissions = .{
                .strictOrigin = true,
                .csp = "default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src 'self' ws://localhost:* ws://127.0.0.1:* http://localhost:* http://127.0.0.1:*;",
                .sandbox = .{
                    .enabled = false,
                },
            },
        },
        .allow_embedded_package = false,
        .default_installer = false,
    }) catch {
        writeErr("failed to initialize aerogel app");
        return 1;
    };
    defer app.deinit();

    const store = state_mod.Store.init(allocator, io) catch {
        writeErr("failed to create state store");
        return 1;
    };
    defer store.deinit();

    const icon_cache = icons_mod.IconCache.init(allocator, io, env) catch {
        writeErr("failed to create icon cache");
        return 1;
    };
    defer icon_cache.deinit();

    const niri_socket = env.get("NIRI_SOCKET");

    const loop = app.tasks() orelse {
        writeErr("aerogel server missing");
        return 1;
    };
    // Runs on the app's loop, with the page server.
    var system = sysinfo.System.start(allocator, io, loop, .{ .ctx = store, .on_event = onSystemEvent });
    defer system.stop();

    var token: [16]u8 = undefined;
    io.random(&token);

    var host = BarHost{
        .system = &system,
        .allocator = allocator,
        .io = io,
        .app = app,
        .store = store,
        .niri_socket = niri_socket,
        .rpc_token = std.fmt.bytesToHex(token, .lower),
        .ui_dir = ui_dir,
        .control_path = control_path,
    };

    const tray = tray_mod.create(allocator, io, onTrayChange, store) catch null;
    defer if (tray) |tr| {
        store.clearTraySource();
        tray_mod.destroy(tr);
    };
    if (tray) |tr| {
        host.tray = tr;
        store.setTraySource(tr, writeTrayJson);
    }

    const srv = app.server orelse {
        writeErr("aerogel server missing");
        return 1;
    };
    // Ahead of the file server, which would expose the current directory.
    srv.useFirst(&host, BarHost.middleware) catch {
        writeErr("failed to register middleware");
        return 1;
    };

    store.startSender(pushPatch, app) catch {
        writeErr("failed to start state sender thread");
        return 1;
    };

    const niri_watcher = if (niri_socket) |sock|
        niri_mod.Watcher.start(allocator, io, sock, store, icon_cache) catch null
    else
        null;
    defer if (niri_watcher) |nw| nw.stop();

    const ui_watcher = if (ui_dir) |dir| live_mod.Watcher.start(allocator, dir, reloadPages, app) catch blk: {
        writeErr("cannot watch the --ui folder; pages won't reload by themselves");
        break :blk null;
    } else null;
    defer if (ui_watcher) |w| w.stop();

    app.start() catch {
        writeErr("failed to start md-bar HTTP server");
        return 1;
    };

    const bar_url = std.fmt.allocPrint(allocator, "http://localhost:{d}/md-bar.html", .{srv.port}) catch {
        writeErr("out of memory building bar URL");
        return 1;
    };
    defer allocator.free(bar_url);

    // `openWindow` blocks until the window closes, and the app's loop serves it meanwhile.
    var window: Window = .{ .init = init, .app = app, .options = .{
        .url = bar_url,
        .browser_wrapper = wrapper,
        .browser_args = proxy_cfg.default_browser_args,
        .stop_flag = &stop_flag,
    } };
    const window_thread = std.Thread.spawn(.{}, Window.run, .{&window}) catch {
        writeErr("failed to start the window thread");
        return 1;
    };
    // Until the window closes, or SIGINT or SIGTERM.
    app.wait();
    stop_flag.store(true, .release);
    window_thread.join();

    return if (window.failed) 1 else 0;
}
