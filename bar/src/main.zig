const std = @import("std");
const aerogel = @import("aerogel");
const sysinfo = @import("sysinfo");
const Niri = @import("niri/niri.zig").Niri;
const Tray = @import("tray/tray.zig").Tray;

const height = 34;

/// Chromium flags for the aerogel daemon's browser, which only runs local aerogel apps. They apply
/// to every app in the daemon, and were chosen by measuring memory:
///   - no GPU, extensions, spare renderer or separate network and storage processes
///   - no background networking, updates or sync (without this the idle bar grew by ~28 MB)
///   - one renderer for everything, with site isolation off: apps share a process, so one that
///     crashes, hangs or is compromised affects the others
/// Site isolation is turned off with feature names only: --disable-site-isolation-trials would
/// put an "unsupported flag" banner over the 34px bar. Chromium keeps only the last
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

/// The page, built by Vite.
const assets = [_]aerogel.Asset{
    .{ .path = "index.html", .bytes = @embedFile("index.html") },
    .{ .path = "app.js", .bytes = @embedFile("app.js") },
    .{ .path = "app.css", .bytes = @embedFile("app.css") },
};

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();

    // Where to read the page from, instead of `assets`.
    var ui_dir: ?[:0]const u8 = null;
    var args = init.minimal.args.iterate();
    _ = args.next();
    if (args.next()) |arg| {
        const dir = args.next();
        if (!std.mem.eql(u8, arg, "--ui") or dir == null or args.next() != null) {
            std.debug.print("usage: md-bar [--ui FOLDER]\n", .{});
            return 2;
        }
        ui_dir = std.Io.Dir.cwd().realPathFileAlloc(init.io, dir.?, arena) catch |err| {
            std.debug.print("md-bar: can't open {s}: {t}\n", .{ dir.?, err });
            return 1;
        };
    }

    const icons: aerogel.utils.icons.Icons = try .init(arena, init.io, init.environ_map);
    var niri: Niri = .{ .icons = &icons };
    var system: sysinfo.Capability = .{ .icons = &icons };
    var tray: Tray = .{ .icons = &icons };

    const app: *aerogel.App = try .init(init, .{
        .config = .{
            .appId = "md-bar",
            .appName = "md-bar",
            .port = 0,
            .appDirectory = ui_dir,
            .browser = "chrome",
            .permissions = .{
                .csp = "default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; font-src 'self' data:; connect-src 'self' ws://localhost:* ws://127.0.0.1:* http://localhost:* http://127.0.0.1:*;",
            },
        },
        .assets = if (ui_dir == null) &assets else null,
        .allow_embedded_package = false,
        .default_installer = false,
        .capabilities = &.{ .init("niri", &niri), .init("sysinfo", &system), .init("tray", &tray) },
    });
    defer app.deinit();

    _ = try app.runDesktopWindow(init, .{
        .widget = .{
            .anchor = &.{ .top, .left, .right },
            .width = 0,
            .height = height,
            .exclusive = height,
            .transparent = true,
            .popouts = true,
        },
        .proxy = init.environ_map.get("MD_BAR_PROXY"),
        .browser_args = browser_args,
    });
    return 0;
}
