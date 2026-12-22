const std = @import("std");
const c = std.c;
const Panel = @import("panels.zig").Panel;

pub const bar_height: u32 = 34;

/// Default app_id Chromium sets for `--app=http://localhost:<port>/md-bar.html`.
pub const default_app_id = "chrome-localhost__md-bar.html-Default";

/// Chromium flags for the aerogel daemon's browser, which only runs local aerogel apps. They apply
/// to every app in the daemon, and were chosen by measuring memory:
///   - no GPU, extensions, spare renderer or separate network and storage processes
///   - no background networking, updates or sync (without this the idle bar grew by ~28 MB)
///   - one renderer for everything, with site isolation off: apps share a process, so one that
///     crashes, hangs or is compromised affects the others
/// Site isolation is turned off with feature names only: --disable-site-isolation-trials would
/// put an "unsupported flag" banner over the 34px bar. Chromium keeps only the last
/// --enable-features/--disable-features, so these repeat aerogel's own entries.
pub const default_browser_args = "--disable-gpu --in-process-gpu" ++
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

/// Build the md-layer-proxy widget config: the bar, then one rule per popout panel. The proxy
/// reads it once, when the daemon's browser starts.
pub fn formatWidgetConfig(allocator: std.mem.Allocator, app_id: []const u8) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    errdefer out.deinit();
    try out.writer.print(
        "{s} layer=top anchor=top,left,right size=0x{d} margin=0,0,0,0 exclusive={d} keyboard=none\n",
        .{ app_id, bar_height, bar_height },
    );
    // exclusive=0 places a panel below the space the bar reserves.
    for (std.enums.values(Panel)) |panel| {
        const size = panel.size();
        try out.writer.print(
            "chrome-localhost__md-bar-{s}.html-Default layer=overlay anchor=top,right size={d}x{d} margin=6,6,0,0 exclusive=0 keyboard={s}\n",
            .{ @tagName(panel), size.w, size.h, if (panel.onHover()) "none" else "on-demand" },
        );
    }
    return out.toOwnedSlice();
}

/// Quote a single token for aerogel's browser_wrapper parser (no shell).
pub fn appendQuotedArg(buf: *std.ArrayList(u8), allocator: std.mem.Allocator, arg: []const u8) !void {
    const needs_quote = arg.len == 0 or
        std.mem.indexOfAny(u8, arg, " \t\r\n\"'\\") != null;
    if (!needs_quote) {
        try buf.appendSlice(allocator, arg);
        return;
    }
    try buf.append(allocator, '"');
    for (arg) |ch| {
        if (ch == '"' or ch == '\\') try buf.append(allocator, '\\');
        try buf.append(allocator, ch);
    }
    try buf.append(allocator, '"');
}

/// Format `<proxy_path> --config <config_path> --` for aerogel's `browser_wrapper`.
pub fn formatBrowserWrapper(
    allocator: std.mem.Allocator,
    proxy_path: []const u8,
    config_path: []const u8,
) ![]u8 {
    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(allocator);
    try appendQuotedArg(&buf, allocator, proxy_path);
    try buf.appendSlice(allocator, " --config ");
    try appendQuotedArg(&buf, allocator, config_path);
    try buf.appendSlice(allocator, " --");
    return buf.toOwnedSlice(allocator);
}

fn isExecutable(io: std.Io, path: []const u8) bool {
    const file = std.Io.Dir.openFileAbsolute(io, path, .{}) catch return false;
    defer file.close(io);
    const st = file.stat(io) catch return false;
    if (st.kind != .file) return false;
    // Also verify execute permission via access(X_OK).
    var zbuf: [std.fs.max_path_bytes]u8 = undefined;
    if (path.len >= zbuf.len) return false;
    @memcpy(zbuf[0..path.len], path);
    zbuf[path.len] = 0;
    return c.access(@ptrCast(&zbuf), 1) == 0;
}

/// Locate the `md-layer-proxy` binary.
pub fn findProxy(
    allocator: std.mem.Allocator,
    io: std.Io,
    env: *const std.process.Environ.Map,
) ![]u8 {
    if (env.get("MD_BAR_PROXY")) |p| {
        if (p.len > 0) {
            if (isExecutable(io, p)) return allocator.dupe(u8, p);
        }
    }

    // Sibling of the running md-bar executable.
    if (std.process.executableDirPathAlloc(io, allocator)) |exe_dir| {
        defer allocator.free(exe_dir);
        const sibling = try std.fs.path.join(allocator, &.{ exe_dir, "md-layer-proxy" });
        if (isExecutable(io, sibling)) return sibling;
        allocator.free(sibling);
    } else |_| {}

    // $PATH
    if (env.get("PATH")) |path_env| {
        var it = std.mem.splitScalar(u8, path_env, ':');
        while (it.next()) |dir| {
            if (dir.len == 0) continue;
            const candidate = try std.fs.path.join(allocator, &.{ dir, "md-layer-proxy" });
            if (isExecutable(io, candidate)) return candidate;
            allocator.free(candidate);
        }
    }

    // ~/.local/bin/md-layer-proxy
    if (env.get("HOME")) |home| {
        const candidate = try std.fs.path.join(allocator, &.{ home, ".local", "bin", "md-layer-proxy" });
        if (isExecutable(io, candidate)) return candidate;
        allocator.free(candidate);
    }

    return error.ProxyNotFound;
}

/// Stable path for the md-layer-proxy config under aerogel's data folder:
/// `$XDG_DATA_HOME/aerogel/md-bar/layer-proxy.conf` (or `~/.local/share/...`).
/// Kept across exits because the shared daemon outlives md-bar.
pub fn configPath(allocator: std.mem.Allocator, env: *const std.process.Environ.Map) ![]u8 {
    if (env.get("XDG_DATA_HOME")) |xdg| {
        if (xdg.len > 0) {
            return std.fs.path.join(allocator, &.{ xdg, "aerogel", "md-bar", "layer-proxy.conf" });
        }
    }
    const home = env.get("HOME") orelse "/tmp";
    return std.fs.path.join(allocator, &.{ home, ".local", "share", "aerogel", "md-bar", "layer-proxy.conf" });
}

/// Write the md-layer-proxy widget config at its stable path under aerogel's data folder.
pub fn writeConfig(
    allocator: std.mem.Allocator,
    io: std.Io,
    env: *const std.process.Environ.Map,
    app_id: []const u8,
) ![]u8 {
    const full_path = try configPath(allocator, env);
    errdefer allocator.free(full_path);

    if (std.fs.path.dirname(full_path)) |dir| {
        try std.Io.Dir.cwd().createDirPath(io, dir);
    }

    const content = try formatWidgetConfig(allocator, app_id);
    defer allocator.free(content);

    const file = try std.Io.Dir.createFileAbsolute(io, full_path, .{
        .truncate = true,
        .permissions = .fromMode(0o600),
    });
    defer file.close(io);
    try file.writeStreamingAll(io, content);
    return full_path;
}

test "formatWidgetConfig has the bar and every panel" {
    const cfg = try formatWidgetConfig(std.testing.allocator, default_app_id);
    defer std.testing.allocator.free(cfg);
    try std.testing.expect(std.mem.startsWith(u8, cfg, "chrome-localhost__md-bar.html-Default layer=top anchor=top,left,right size=0x34 margin=0,0,0,0 exclusive=34 keyboard=none\n"));
    try std.testing.expect(std.mem.indexOf(u8, cfg, "chrome-localhost__md-bar-audio.html-Default layer=overlay") != null);
    try std.testing.expectEqual(1 + std.enums.values(Panel).len, std.mem.count(u8, cfg, "\n"));
}

test "formatBrowserWrapper quotes paths with spaces and omits shell" {
    const w = try formatBrowserWrapper(std.testing.allocator, "/opt/my proxy/md-layer-proxy", "/tmp/a \"b\".conf");
    defer std.testing.allocator.free(w);
    try std.testing.expectEqualStrings(
        "\"/opt/my proxy/md-layer-proxy\" --config \"/tmp/a \\\"b\\\".conf\" --",
        w,
    );
}

test "configPath uses XDG_DATA_HOME under aerogel data folder" {
    var env = std.process.Environ.Map.init(std.testing.allocator);
    defer env.deinit();
    try env.put("HOME", "/home/test");
    try env.put("XDG_DATA_HOME", "/tmp/xdg-data");

    const path = try configPath(std.testing.allocator, &env);
    defer std.testing.allocator.free(path);
    try std.testing.expectEqualStrings("/tmp/xdg-data/aerogel/md-bar/layer-proxy.conf", path);
}

test "configPath falls back to HOME/.local/share" {
    var env = std.process.Environ.Map.init(std.testing.allocator);
    defer env.deinit();
    try env.put("HOME", "/home/test");

    const path = try configPath(std.testing.allocator, &env);
    defer std.testing.allocator.free(path);
    try std.testing.expectEqualStrings("/home/test/.local/share/aerogel/md-bar/layer-proxy.conf", path);
}
