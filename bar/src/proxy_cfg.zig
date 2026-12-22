const std = @import("std");
const c = std.c;
const linux = std.os.linux;
const schema = @import("proxy_schema");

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

/// Build the md-layer-proxy widget config, one rule for the bar. The proxy reads it once, when
/// the daemon's browser starts.
///
/// `control` lets the page, through md-bar, grow the surface below the bar to show a popout panel (the
/// reserved space stays the bar's height). The page can't be transparent in Chromium, so the
/// proxy rewrites two key colours used in bar.css: one disappears, one becomes the
/// background, which is see-through if `background_alpha` is below ff.
pub fn formatWidgetConfig(allocator: std.mem.Allocator, app_id: []const u8, control_path: []const u8) ![]u8 {
    const file: schema.File = .{ .widgets = &.{.{
        .app_id = app_id,
        .anchor = &.{ .top, .left, .right },
        .size = .{ .width = 0, .height = bar_height },
        .exclusive = bar_height,
        .control = control_path,
        .keys = &.{
            .{ .from = key_clear, .to = "00000000" },
            .{ .from = key_background, .to = background ++ background_alpha },
        },
    }} };
    return std.json.Stringify.valueAlloc(allocator, file, .{ .whitespace = .indent_2, .emit_null_optional_fields = false });
}

/// The key colours and what `key_background` turns into; bar.css paints with the keys.
pub const key_clear = "010302";
pub const key_background = "1d1e2f";
const background = "1e1e2e";
const background_alpha = "ff";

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

/// Where md-layer-proxy listens for the bar's size. Short, as Unix socket paths must be.
pub fn controlPath(allocator: std.mem.Allocator, env: *const std.process.Environ.Map) ![]u8 {
    return std.fs.path.join(allocator, &.{ env.get("XDG_RUNTIME_DIR") orelse "/tmp", "md-bar-layer.sock" });
}

/// Send one datagram to the proxy. Never blocks; a proxy that isn't there is ignored.
pub fn sendControl(path: []const u8, message: []const u8) void {
    var addr: linux.sockaddr.un = .{ .family = linux.AF.UNIX, .path = @splat(0) };
    if (path.len >= addr.path.len) return;
    @memcpy(addr.path[0..path.len], path);
    const rc = linux.socket(linux.AF.UNIX, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0);
    if (linux.errno(rc) != .SUCCESS) return;
    const fd: linux.fd_t = @intCast(rc);
    defer _ = linux.close(fd);
    _ = linux.sendto(fd, message.ptr, message.len, linux.MSG.NOSIGNAL, @ptrCast(&addr), @sizeOf(linux.sockaddr.un));
}

/// Stable path for the md-layer-proxy config under aerogel's data folder:
/// `$XDG_DATA_HOME/aerogel/md-bar/layer-proxy.json` (or `~/.local/share/...`).
/// Kept across exits because the shared daemon outlives md-bar.
pub fn configPath(allocator: std.mem.Allocator, env: *const std.process.Environ.Map) ![]u8 {
    if (env.get("XDG_DATA_HOME")) |xdg| {
        if (xdg.len > 0) {
            return std.fs.path.join(allocator, &.{ xdg, "aerogel", "md-bar", "layer-proxy.json" });
        }
    }
    const home = env.get("HOME") orelse "/tmp";
    return std.fs.path.join(allocator, &.{ home, ".local", "share", "aerogel", "md-bar", "layer-proxy.json" });
}

/// Write the md-layer-proxy widget config at its stable path under aerogel's data folder.
pub fn writeConfig(
    allocator: std.mem.Allocator,
    io: std.Io,
    env: *const std.process.Environ.Map,
    app_id: []const u8,
    control_path: []const u8,
) ![]u8 {
    const full_path = try configPath(allocator, env);
    errdefer allocator.free(full_path);

    if (std.fs.path.dirname(full_path)) |dir| {
        try std.Io.Dir.cwd().createDirPath(io, dir);
    }

    const content = try formatWidgetConfig(allocator, app_id, control_path);
    defer allocator.free(content);

    const file = try std.Io.Dir.createFileAbsolute(io, full_path, .{
        .truncate = true,
        .permissions = .fromMode(0o600),
    });
    defer file.close(io);
    try file.writeStreamingAll(io, content);
    return full_path;
}

test "formatWidgetConfig is one rule for the bar" {
    const allocator = std.testing.allocator;
    const text = try formatWidgetConfig(allocator, default_app_id, "/run/a \"b\".sock");
    defer allocator.free(text);
    const parsed = try std.json.parseFromSlice(schema.File, allocator, text, .{});
    defer parsed.deinit();

    try std.testing.expectEqual(@as(usize, 1), parsed.value.widgets.len);
    const bar = parsed.value.widgets[0];
    try std.testing.expectEqualStrings(default_app_id, bar.app_id);
    try std.testing.expectEqual(schema.Layer.top, bar.layer);
    try std.testing.expectEqualSlices(schema.Edge, &.{ .top, .left, .right }, bar.anchor);
    try std.testing.expectEqual(schema.Size{ .width = 0, .height = bar_height }, bar.size);
    try std.testing.expectEqual(@as(i32, bar_height), bar.exclusive);
    try std.testing.expectEqual(schema.Keyboard.none, bar.keyboard);
    try std.testing.expectEqualStrings("/run/a \"b\".sock", bar.control.?);
    try std.testing.expectEqualStrings("00000000", bar.keys[0].to);
    try std.testing.expectEqualStrings("1e1e2eff", bar.keys[1].to);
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
    try std.testing.expectEqualStrings("/tmp/xdg-data/aerogel/md-bar/layer-proxy.json", path);
}

test "configPath falls back to HOME/.local/share" {
    var env = std.process.Environ.Map.init(std.testing.allocator);
    defer env.deinit();
    try env.put("HOME", "/home/test");

    const path = try configPath(std.testing.allocator, &env);
    defer std.testing.allocator.free(path);
    try std.testing.expectEqualStrings("/home/test/.local/share/aerogel/md-bar/layer-proxy.json", path);
}
