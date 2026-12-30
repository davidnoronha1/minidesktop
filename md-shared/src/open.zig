//! Opening web addresses.

const std = @import("std");
const Allocator = std.mem.Allocator;
const aerogel = @import("aerogel");
const windows = @import("windows.zig");
const Apps = @import("apps.zig").Apps;

/// Opens web addresses in the browser that is already open, and brings its window into view.
pub const OpenCap = struct {
    /// To find the default browser's window by its `StartupWMClass`.
    apps: *Apps,
    io: std.Io = undefined,
    socket_path: ?[]const u8 = null,

    pub const Command = union(enum) {
        url: struct { url: []const u8 },
    };

    pub fn start(self: *OpenCap, host: aerogel.CapabilityHost) !void {
        self.io = host.io;
        self.socket_path = host.environ_map.get("NIRI_SOCKET");
    }
    pub fn stop(_: *OpenCap) void {}

    pub fn run(self: *OpenCap, arena: Allocator, command: Command) !void {
        const url = command.url.url;
        if (!isWebUrl(url)) return error.NotAWebAddress;
        // First, because browsers put the new tab in their last active window. They can't raise that
        // window themselves: niri's activation token has often expired by the time a search is typed.
        if (self.socket_path) |path| self.focusBrowser(arena, path) catch |err| {
            std.debug.print("open.url: can't focus the browser: {t}\n", .{err});
        };
        try aerogel.utils.spawnDetached(arena, &.{ "xdg-open", url });
    }

    fn focusBrowser(self: *OpenCap, arena: Allocator, socket_path: []const u8) !void {
        const result = try std.process.run(arena, self.io, .{
            .argv = &.{ "xdg-settings", "get", "default-web-browser" },
            .stdout_limit = .limited(4096),
            .stderr_limit = .limited(4096),
        });
        const id = std.mem.trim(u8, result.stdout, " \r\n");
        const wm_class = if (self.apps.get(id)) |app| app.wm_class else "";
        const window = browserWindow(try windows.list(arena, self.io, socket_path, ""), id, wm_class) orelse return;
        try windows.focus(self.io, socket_path, window);
    }
};

/// The window used last of the application with this desktop file ID; `list` has the most recently
/// focused first. A window's app ID is by convention the file's name, or else its `StartupWMClass`.
pub fn browserWindow(list: []const windows.WindowInfo, desktop_id: []const u8, wm_class: []const u8) ?u64 {
    const name = std.mem.cutSuffix(u8, desktop_id, ".desktop") orelse return null;
    for (list) |window| {
        if (window.appId.len == 0) continue;
        if (std.ascii.eqlIgnoreCase(window.appId, name) or std.ascii.eqlIgnoreCase(window.appId, wm_class)) return window.id;
    }
    return null;
}

/// Only what a browser opens: xdg-open would also run handlers for files and other schemes.
pub fn isWebUrl(url: []const u8) bool {
    for (url) |ch| if (ch <= ' ' or ch == 0x7f) return false;
    const uri = std.Uri.parse(url) catch return false;
    return (std.mem.eql(u8, uri.scheme, "https") or std.mem.eql(u8, uri.scheme, "http")) and uri.host != null;
}

const testing = std.testing;

test "only web addresses may be opened" {
    for ([_][]const u8{ "https://example.com/?q=a%20b", "http://localhost:8080" }) |url| {
        try testing.expect(isWebUrl(url));
    }
    for ([_][]const u8{ "file:///etc/passwd", "javascript:alert(1)", "--help", "", "https:", "https://a b", "mailto:a@b.c" }) |url| {
        try testing.expect(!isWebUrl(url));
    }
}

test "open: refuses anything but web addresses" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var apps = try Apps.init(arena.allocator(), testing.io, &std.process.Environ.Map.init(arena.allocator()), null);
    var cap: OpenCap = .{ .apps = &apps };
    try testing.expectError(error.NotAWebAddress, cap.run(arena.allocator(), .{ .url = .{ .url = "file:///etc/passwd" } }));
}
