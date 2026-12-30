const std = @import("std");
const aerogel = @import("aerogel");
const build_options = @import("build_options");
const sysinfo = @import("sysinfo");
const Niri = @import("niri").Niri;
const Tray = @import("tray").Tray;
const TabAudio = @import("tab_audio.zig").TabAudio;

// The last row exposes the transparency key. See ui/bar/page.css.
const visible_height = 34;

/// Chromium flags for the aerogel daemon's browser, which only runs local aerogel apps. They apply
/// to every app in the daemon, and were chosen by measuring memory:
///   - no GPU, extensions, spare renderer or separate network and storage processes
///   - no background networking, updates or sync (without this the idle bar grew by ~28 MB)
///   - one renderer for everything, with site isolation off: apps share a process, so one that
///     crashes, hangs or is compromised affects the others
/// Site isolation is turned off with feature names only: --disable-site-isolation-trials would
/// put an "unsupported flag" banner over the 35px bar. Chromium keeps only the last
/// --enable-features/--disable-features, so these repeat aerogel's own entries.
const browser_args = "--disable-gpu --in-process-gpu" ++
    " --process-per-site --renderer-process-limit=1" ++
    " --disable-extensions --disable-component-extensions-with-background-pages" ++
    " --disable-background-networking --disable-component-update --disable-sync" ++
    " --disable-breakpad --disable-domain-reliability --no-pings" ++
    " --enable-features=WindowControlsOverlay,NetworkServiceInProcess2" ++
    " --disable-features=OutdatedBuildDetector,NetworkServiceOutOfProcess,StorageServiceOutOfProcess" ++
    ",SpareRendererForSitePerProcess,IsolateOrigins,site-per-process,SitePerProcess" ++
    ",IsolateSandboxedIframes,OriginKeyedProcessesByDefault" ++
    ",Translate,MediaRouter,OptimizationHints,OptimizationGuideModelDownloading,BackForwardCache" ++
    ",AutofillServerCommunication,SegmentationPlatform,HistoryEmbeddings,Compose,LensOverlay";

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();

    // Where to read the page from, instead of the embedded package.
    var ui_dir: ?[:0]const u8 = null;
    var args = init.minimal.args.iterate();
    _ = args.next();
    const first = args.next();
    const power = if (first) |arg| std.mem.eql(u8, arg, "--power") else false;
    if (if (power) args.next() else first) |arg| {
        const dir = args.next();
        if (!std.mem.eql(u8, arg, "--ui") or dir == null or args.next() != null) {
            std.debug.print("usage: md-bar [--power] [--ui FOLDER]\n", .{});
            return 2;
        }
        ui_dir = std.Io.Dir.cwd().realPathFileAlloc(init.io, dir.?, arena) catch |err| {
            std.debug.print("md-bar: can't open {s}: {t}\n", .{ dir.?, err });
            return 1;
        };
    } else if (!build_options.production and init.environ_map.get("AEROGEL_DEV_URL") == null) {
        const default_dir = build_options.dev_ui_dir orelse return error.MissingDevUiDir;
        ui_dir = std.Io.Dir.cwd().realPathFileAlloc(init.io, default_dir, arena) catch |err| {
            std.debug.print("md-bar: can't open {s}: {t}\n", .{ default_dir, err });
            return 1;
        };
    }

    const icons: aerogel.utils.icons.Icons = try .init(arena, init.io, init.environ_map);
    var session: @import("actions.zig").Session = .{};
    var shortcuts: @import("actions.zig").Shortcuts = .{};
    var niri: Niri = .{ .icons = &icons };
    var system: sysinfo.Capability = .{ .icons = &icons, .grouping = @import("groups.zig").policy };
    var tray: Tray = .{ .icons = &icons };
    var tab_audio: TabAudio = .{};

    const name = if (power) "md-power" else "md-bar";
    const app: *aerogel.App = try .init(init, .{
        .config = .{
            .appId = name,
            .appName = name,
            .port = 0,
            .appDirectory = ui_dir,
            .browser = "chrome",
            .permissions = .{
                .csp = "default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; font-src 'self' data:; connect-src 'self' ws://localhost:* ws://127.0.0.1:* http://localhost:* http://127.0.0.1:*;",
            },
        },
        .assets = if (!build_options.production and ui_dir == null) &.{} else null,
        .watch_ui = ui_dir != null,
        .allow_embedded_package = build_options.production and ui_dir == null,
        .default_installer = false,
        .capabilities = if (power) &.{.init("session", &session)} else &.{ .init("shortcuts", &shortcuts), .init("niri", &niri), .init("sysinfo", &system), .init("tray", &tray), .init("tab_audio", &tab_audio) },
    });
    defer app.deinit();
    if (build_options.production and ui_dir == null and init.environ_map.get("AEROGEL_DEV_URL") == null and app.package == null) return error.MissingFrontendBundle;

    _ = try app.runDesktopWindow(init, .{
        .widget = if (power) .{
            .layer = .overlay,
            .anchor = &.{ .top, .left, .right },
            .width = 0,
            .height = visible_height + 1,
            .exclusive = -1,
            .keyboard = .exclusive,
            .transparent = true,
            // Use the proxy's explicit input region for the full bar strip.
            .popouts = true,
        } else .{
            .anchor = &.{ .top, .left, .right },
            .width = 0,
            .height = visible_height + 1,
            .exclusive = visible_height,
            .transparent = true,
            .popouts = true,
        },
        .proxy = init.environ_map.get("MD_BAR_PROXY"),
        .browser_args = browser_args,
        // The bar is usually what starts the daemon, and md-launch's tabs and tab_audio.zig need the hub.
        .hub = true,
    });
    return 0;
}
