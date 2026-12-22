const std = @import("std");
const c = std.c;

pub const bar_height: u32 = 34;

/// Default app_id Chromium sets for `--app=http://localhost:<port>/`.
pub const default_app_id = "chrome-localhost__-Default";

/// Build the md-layer-proxy widget config text for the top bar.
pub fn formatWidgetConfig(allocator: std.mem.Allocator, app_id: []const u8) ![]u8 {
    return std.fmt.allocPrint(
        allocator,
        "{s} layer=top anchor=top,left,right size=0x{d} margin=0,0,0,0 exclusive={d} keyboard=none\n",
        .{ app_id, bar_height, bar_height },
    );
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

/// Appended to the wrapper so these reach Chromium after its own arguments. A 34px bar has no use
/// for a GPU, and dropping it saves about 115 MB.
const low_memory = " /bin/sh -c 'exec \"$0\" \"$@\" --disable-gpu --in-process-gpu'";

/// Format `<proxy_path> --config <config_path> -- sh ...` for aerogel's `browser_wrapper`.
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
    try buf.appendSlice(allocator, low_memory);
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

/// Write the temporary md-layer-proxy widget config into $XDG_RUNTIME_DIR (or /tmp).
pub fn writeTempConfig(
    allocator: std.mem.Allocator,
    io: std.Io,
    env: *const std.process.Environ.Map,
    app_id: []const u8,
) ![]u8 {
    const base = if (env.get("XDG_RUNTIME_DIR")) |r|
        (if (r.len > 0) r else "/tmp")
    else
        "/tmp";
    const pid = c.getpid();
    const filename = try std.fmt.allocPrint(allocator, "md-bar-{d}.conf", .{pid});
    defer allocator.free(filename);
    const full_path = try std.fs.path.join(allocator, &.{ base, filename });
    errdefer allocator.free(full_path);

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

/// Compute dedicated browser profile directory: <data>/aerogel/bar-browser.
pub fn browserDataDir(allocator: std.mem.Allocator, env: *const std.process.Environ.Map) ![]u8 {
    if (env.get("XDG_DATA_HOME")) |xdg| {
        if (xdg.len > 0) {
            return std.fs.path.join(allocator, &.{ xdg, "aerogel", "bar-browser" });
        }
    }
    const home = env.get("HOME") orelse "/tmp";
    return std.fs.path.join(allocator, &.{ home, ".local", "share", "aerogel", "bar-browser" });
}

test "formatWidgetConfig produces expected line" {
    const cfg = try formatWidgetConfig(std.testing.allocator, "chrome-localhost__-Default");
    defer std.testing.allocator.free(cfg);
    try std.testing.expectEqualStrings(
        "chrome-localhost__-Default layer=top anchor=top,left,right size=0x34 margin=0,0,0,0 exclusive=34 keyboard=none\n",
        cfg,
    );
}

test "formatBrowserWrapper quotes paths with spaces" {
    const w = try formatBrowserWrapper(std.testing.allocator, "/opt/my proxy/md-layer-proxy", "/tmp/a \"b\".conf");
    defer std.testing.allocator.free(w);
    try std.testing.expectEqualStrings(
        "\"/opt/my proxy/md-layer-proxy\" --config \"/tmp/a \\\"b\\\".conf\" --" ++ low_memory,
        w,
    );
}

test "browserDataDir respects XDG_DATA_HOME" {
    var env = std.process.Environ.Map.init(std.testing.allocator);
    defer env.deinit();
    try env.put("HOME", "/home/test");
    try env.put("XDG_DATA_HOME", "/tmp/xdg-data");

    const dir = try browserDataDir(std.testing.allocator, &env);
    defer std.testing.allocator.free(dir);
    try std.testing.expectEqualStrings("/tmp/xdg-data/aerogel/bar-browser", dir);
}
