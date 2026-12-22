//! Session / compositor detection and PATH-only backend discovery.
//!
//! All detection is based purely on environment variables and a PATH search
//! for executable files. Nothing is executed and no config files are read.

const std = @import("std");

pub const SessionInfo = struct {
    /// "wayland", "x11", "tty", or "unknown"
    session_type: []const u8,
    /// Detected compositor / desktop id: niri, sway, hyprland, i3, river,
    /// labwc, gnome, kde, wayland, x11, unknown.
    compositor: []const u8,
    /// Environment id used to pick autostart snippets (same vocabulary).
    environment: []const u8,
    /// Raw XDG_CURRENT_DESKTOP (for display/debugging).
    desktop: []const u8,
    wayland_display: []const u8,
    x11_display: []const u8,
};

pub const BackendStatus = struct {
    id: []const u8,
    available: bool,
    /// Absolute path of the executable found on PATH (never executed).
    path: ?[]const u8,
    /// Executable name to put in generated commands (e.g. "awww" when only
    /// the renamed swww is installed).
    bin: []const u8,
};

pub const BackendSpec = struct {
    id: []const u8,
    /// Candidate executable names, in preference order.
    bins: []const []const u8,
};

/// Backends in display order. Detection is a PATH lookup only: nothing is
/// ever executed. The web UI owns the per-backend mode/command logic.
pub const BACKENDS = [_]BackendSpec{
    .{ .id = "swaybg", .bins = &.{"swaybg"} },
    .{ .id = "feh", .bins = &.{"feh"} },
    .{ .id = "xwallpaper", .bins = &.{"xwallpaper"} },
    .{ .id = "gsettings", .bins = &.{"gsettings"} },
    .{ .id = "hyprpaper", .bins = &.{"hyprpaper"} },
    // swww was renamed awww upstream; accept either.
    .{ .id = "swww", .bins = &.{ "swww", "awww" } },
    .{ .id = "plasma", .bins = &.{"plasma-apply-wallpaperimage"} },
};

fn envGet(env: *const std.process.Environ.Map, key: []const u8) []const u8 {
    return env.get(key) orelse "";
}

fn containsCi(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (haystack.len < needle.len) return false;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[i .. i + needle.len], needle)) return true;
    }
    return false;
}

/// Splits a colon-separated desktop list and checks whether any token matches
/// (case-insensitively, substring match as some sessions report e.g.
/// "Hyprland" or "GNOME" or "KDE").
fn desktopHas(desktop: []const u8, needle: []const u8) bool {
    var it = std.mem.splitScalar(u8, desktop, ':');
    while (it.next()) |token| {
        if (containsCi(token, needle)) return true;
    }
    return false;
}

pub fn detectSession(env: *const std.process.Environ.Map) SessionInfo {
    const wayland_display = envGet(env, "WAYLAND_DISPLAY");
    const x11_display = envGet(env, "DISPLAY");
    const xdg_type = envGet(env, "XDG_SESSION_TYPE");
    const desktop = envGet(env, "XDG_CURRENT_DESKTOP");

    const session_type: []const u8 = blk: {
        if (std.ascii.eqlIgnoreCase(xdg_type, "wayland")) break :blk "wayland";
        if (std.ascii.eqlIgnoreCase(xdg_type, "x11")) break :blk "x11";
        if (std.ascii.eqlIgnoreCase(xdg_type, "tty")) break :blk "tty";
        if (wayland_display.len > 0) break :blk "wayland";
        if (x11_display.len > 0) break :blk "x11";
        break :blk "unknown";
    };

    // XDG_SESSION_DESKTOP / DESKTOP_SESSION are weaker hints that some
    // display managers set instead of XDG_CURRENT_DESKTOP.
    const hint = if (desktop.len > 0) desktop else if (envGet(env, "XDG_SESSION_DESKTOP").len > 0)
        envGet(env, "XDG_SESSION_DESKTOP")
    else
        envGet(env, "DESKTOP_SESSION");

    var compositor: []const u8 = "unknown";
    if (envGet(env, "NIRI_SOCKET").len > 0 or desktopHas(hint, "niri")) {
        compositor = "niri";
    } else if (envGet(env, "SWAYSOCK").len > 0 or desktopHas(hint, "sway")) {
        compositor = "sway";
    } else if (envGet(env, "HYPRLAND_INSTANCE_SIGNATURE").len > 0 or desktopHas(hint, "hyprland")) {
        compositor = "hyprland";
    } else if (desktopHas(hint, "river")) {
        compositor = "river";
    } else if (desktopHas(hint, "labwc")) {
        compositor = "labwc";
    } else if (envGet(env, "GNOME_DESKTOP_SESSION_ID").len > 0 or desktopHas(hint, "gnome") or desktopHas(hint, "ubuntu")) {
        compositor = "gnome";
    } else if (envGet(env, "KDE_FULL_SESSION").len > 0 or desktopHas(hint, "kde") or desktopHas(hint, "plasma")) {
        compositor = "kde";
    } else if (envGet(env, "WAYFIRE_SOCKET").len > 0 or desktopHas(hint, "wayfire")) {
        compositor = "wayfire";
    } else if (envGet(env, "I3SOCK").len > 0 or desktopHas(hint, "i3")) {
        compositor = "i3";
    } else if (std.mem.eql(u8, session_type, "wayland")) {
        compositor = "wayland";
    } else if (std.mem.eql(u8, session_type, "x11")) {
        compositor = "x11";
    }

    return .{
        .session_type = session_type,
        .compositor = compositor,
        .environment = compositor,
        .desktop = desktop,
        .wayland_display = wayland_display,
        .x11_display = x11_display,
    };
}

fn isExecutableFile(path: []const u8) bool {
    if (path.len == 0 or path.len >= 4096) return false;
    var buf: [4096]u8 = undefined;
    @memcpy(buf[0..path.len], path);
    buf[path.len] = 0;
    const linux = std.os.linux;
    var st: linux.Statx = undefined;
    const rc = linux.statx(linux.AT.FDCWD, @ptrCast(&buf), 0, .{ .TYPE = true, .MODE = true }, &st);
    if (linux.errno(rc) != .SUCCESS) return false;
    if (!linux.S.ISREG(@intCast(st.mode))) return false;
    return (st.mode & 0o111) != 0;
}

/// Searches PATH (only) for an executable regular file named `bin`.
pub fn findInPath(alloc: std.mem.Allocator, env: *const std.process.Environ.Map, bin: []const u8) !?[]u8 {
    const path_env = envGet(env, "PATH");
    if (path_env.len == 0) return null;
    var it = std.mem.splitScalar(u8, path_env, ':');
    while (it.next()) |dir| {
        if (dir.len == 0) continue;
        const cand = try std.fs.path.join(alloc, &.{ dir, bin });
        if (isExecutableFile(cand)) return cand;
        alloc.free(cand);
    }
    return null;
}

pub fn detectBackends(alloc: std.mem.Allocator, env: *const std.process.Environ.Map) ![]BackendStatus {
    const out = try alloc.alloc(BackendStatus, BACKENDS.len);
    for (BACKENDS, 0..) |spec, i| {
        out[i] = .{ .id = spec.id, .available = false, .path = null, .bin = spec.bins[0] };
        for (spec.bins) |bin| {
            if (try findInPath(alloc, env, bin)) |found| {
                out[i] = .{ .id = spec.id, .available = true, .path = found, .bin = bin };
                break;
            }
        }
    }
    return out;
}

// ---------------------------------------------------------------------------
// Unit tests
// ---------------------------------------------------------------------------

fn testEnv(pairs: []const struct { []const u8, []const u8 }) !std.process.Environ.Map {
    var map = std.process.Environ.Map.init(std.testing.allocator);
    errdefer map.deinit();
    for (pairs) |p| try map.put(p[0], p[1]);
    return map;
}

test "detect niri Wayland session from env" {
    var env = try testEnv(&.{
        .{ "XDG_SESSION_TYPE", "wayland" },
        .{ "WAYLAND_DISPLAY", "wayland-1" },
        .{ "NIRI_SOCKET", "/run/user/1000/niri.sock" },
        .{ "XDG_CURRENT_DESKTOP", "niri" },
    });
    defer env.deinit();
    const s = detectSession(&env);
    try std.testing.expectEqualStrings("wayland", s.session_type);
    try std.testing.expectEqualStrings("niri", s.compositor);
    try std.testing.expectEqualStrings("niri", s.environment);
    try std.testing.expectEqualStrings("wayland-1", s.wayland_display);
}

test "detect compositor from desktop string and socket env" {
    var env1 = try testEnv(&.{
        .{ "WAYLAND_DISPLAY", "wayland-0" },
        .{ "HYPRLAND_INSTANCE_SIGNATURE", "abc" },
        .{ "XDG_CURRENT_DESKTOP", "Hyprland" },
    });
    defer env1.deinit();
    try std.testing.expectEqualStrings("hyprland", detectSession(&env1).compositor);

    var env2 = try testEnv(&.{
        .{ "XDG_SESSION_TYPE", "x11" },
        .{ "DISPLAY", ":0" },
        .{ "XDG_CURRENT_DESKTOP", "GNOME" },
        .{ "GNOME_DESKTOP_SESSION_ID", "this-is-deprecated" },
    });
    defer env2.deinit();
    const s2 = detectSession(&env2);
    try std.testing.expectEqualStrings("x11", s2.session_type);
    try std.testing.expectEqualStrings("gnome", s2.compositor);
    try std.testing.expectEqualStrings(":0", s2.x11_display);

    var env3 = try testEnv(&.{
        .{ "DISPLAY", ":0" },
        .{ "KDE_FULL_SESSION", "true" },
        .{ "XDG_CURRENT_DESKTOP", "KDE" },
    });
    defer env3.deinit();
    try std.testing.expectEqualStrings("kde", detectSession(&env3).compositor);

    var env4 = try testEnv(&.{
        .{ "XDG_SESSION_TYPE", "x11" },
        .{ "DISPLAY", ":0" },
    });
    defer env4.deinit();
    try std.testing.expectEqualStrings("x11", detectSession(&env4).compositor);
}

fn zpath(buf: []u8, a: []const u8, b: []const u8) ![*:0]const u8 {
    const p = try std.fmt.bufPrint(buf, "{s}{s}\x00", .{ a, b });
    return @ptrCast(p.ptr);
}

fn writeFixtureFile(dir: []const u8, name: []const u8, mode: u32) !void {
    var pz: [512]u8 = undefined;
    const linux = std.os.linux;
    const rc = linux.openat(linux.AT.FDCWD, try zpath(&pz, dir, name), .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, mode);
    if (linux.errno(rc) != .SUCCESS) return error.OpenFailed;
    const fd: c_int = @intCast(rc);
    defer _ = std.c.close(fd);
    const content = "#!/bin/sh\nexit 1\n";
    _ = std.c.write(fd, content.ptr, content.len);
}

fn makeFixtureDir(buf: []u8) ![]const u8 {
    const pid = std.os.linux.getpid();
    // $TMPDIR if set (tests are run with it pointing at a scratch dir), else /tmp.
    const tmp = std.c.getenv("TMPDIR");
    const base: []const u8 = if (tmp) |t| std.mem.span(t) else "/tmp";
    const path = try std.fmt.bufPrint(buf, "{s}/mdwp-session-{d}", .{ base, pid });
    var pz: [512]u8 = undefined;
    const linux = std.os.linux;
    const rc = linux.mkdirat(linux.AT.FDCWD, try zpath(&pz, path, ""), 0o755);
    if (linux.errno(rc) != .SUCCESS) return error.MakeDirFailed;
    return path;
}

test "PATH-only backend detection finds only fixture executables" {
    const alloc = std.testing.allocator;
    const linux = std.os.linux;
    var dir_buf: [400]u8 = undefined;
    const dir = try makeFixtureDir(&dir_buf);
    const files = [_][]const u8{ "/feh", "/swaybg", "/awww" };
    defer {
        var pz: [512]u8 = undefined;
        for (files) |f| {
            if (zpath(&pz, dir, f)) |p| {
                _ = linux.unlinkat(linux.AT.FDCWD, p, 0);
            } else |_| {}
        }
        if (zpath(&pz, dir, "")) |p| {
            _ = linux.unlinkat(linux.AT.FDCWD, p, linux.AT.REMOVEDIR);
        } else |_| {}
    }
    // Executable 'feh' and 'awww' (renamed swww); non-executable 'swaybg'.
    // The fixtures `exit 1`, and detection must never run them anyway.
    try writeFixtureFile(dir, "/feh", 0o755);
    try writeFixtureFile(dir, "/awww", 0o755);
    try writeFixtureFile(dir, "/swaybg", 0o644);

    var env = try testEnv(&.{.{ "PATH", dir }});
    defer env.deinit();
    const statuses = try detectBackends(alloc, &env);
    defer {
        for (statuses) |st| if (st.path) |p| alloc.free(p);
        alloc.free(statuses);
    }
    for (statuses) |st| {
        if (std.mem.eql(u8, st.id, "feh")) {
            try std.testing.expect(st.available);
            try std.testing.expect(std.mem.endsWith(u8, st.path.?, "/feh"));
        } else if (std.mem.eql(u8, st.id, "swww")) {
            try std.testing.expect(st.available);
            try std.testing.expectEqualStrings("awww", st.bin);
        } else {
            try std.testing.expect(!st.available);
            try std.testing.expect(st.path == null);
        }
    }
}

test "detect sway, river, labwc and wayfire; session desktop fallbacks" {
    const cases = [_]struct { k: []const u8, v: []const u8, want: []const u8 }{
        .{ .k = "SWAYSOCK", .v = "/run/user/1000/sway-ipc.sock", .want = "sway" },
        .{ .k = "XDG_CURRENT_DESKTOP", .v = "river", .want = "river" },
        .{ .k = "XDG_CURRENT_DESKTOP", .v = "labwc:wlroots", .want = "labwc" },
        .{ .k = "XDG_SESSION_DESKTOP", .v = "wayfire", .want = "wayfire" },
        .{ .k = "DESKTOP_SESSION", .v = "plasma", .want = "kde" },
    };
    for (cases) |c| {
        var env = try testEnv(&.{ .{ "WAYLAND_DISPLAY", "wayland-1" }, .{ c.k, c.v } });
        defer env.deinit();
        const s = detectSession(&env);
        try std.testing.expectEqualStrings(c.want, s.compositor);
        try std.testing.expectEqualStrings("wayland", s.session_type);
    }
    var env = try testEnv(&.{.{ "WAYLAND_DISPLAY", "wayland-0" }});
    defer env.deinit();
    try std.testing.expectEqualStrings("wayland", detectSession(&env).compositor);
}
