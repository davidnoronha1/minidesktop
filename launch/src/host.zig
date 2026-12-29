//! What the page can ask of the system, exposed as aerogel compiled-in Zig
//! capabilities (`apps.*`, `open.url`, `chat.open`). `launch/src/host.ts` has
//! the TypeScript types.

const std = @import("std");
const Allocator = std.mem.Allocator;
const aerogel = @import("aerogel");
pub const AppsCap = @import("md-shared").apps.AppsCap;
const windows = @import("windows.zig");

/// Opens web addresses in the browser that is already open, and brings its window into view.
pub const OpenCap = struct {
    apps: *@import("md-shared").apps.Apps,
    shared: Shared = .{},
    io: std.Io = undefined,
    socket_path: ?[]const u8 = null,

    const Shared = @import("md-shared").apps.OpenCap;
    pub const Command = Shared.Command;

    pub fn start(self: *OpenCap, host: aerogel.CapabilityHost) !void {
        self.io = host.io;
        self.socket_path = host.environ_map.get("NIRI_SOCKET");
        try self.shared.start(host);
    }
    pub fn stop(self: *OpenCap) void {
        self.shared.stop();
    }

    pub fn run(self: *OpenCap, arena: Allocator, command: Command) !void {
        // First, because browsers put the new tab in their last active window. They can't raise that
        // window themselves: niri's activation token has often expired by the time a search is typed.
        if (self.socket_path) |path| self.focusBrowser(arena, path) catch |err| {
            std.debug.print("md-launch: can't focus the browser: {t}\n", .{err});
        };
        try self.shared.run(arena, command);
    }

    fn focusBrowser(self: *OpenCap, arena: Allocator, socket_path: []const u8) !void {
        const result = try std.process.run(arena, self.io, .{
            .argv = &.{ "xdg-settings", "get", "default-web-browser" },
            .stdout_limit = .limited(4096),
            .stderr_limit = .limited(4096),
        });
        const id = std.mem.trim(u8, result.stdout, " \r\n");
        const wm_class = if (self.apps.get(id)) |app| app.wm_class else "";
        const window = browserWindow(try windows.list(arena, self.io, socket_path), id, wm_class) orelse return;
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

pub const ChatCap = struct {
    host: aerogel.CapabilityHost = undefined,
    pub const Command = union(enum) {
        open: struct { prompt: []const u8, answer: ?[]const u8 = null },
    };
    pub fn start(self: *ChatCap, host: aerogel.CapabilityHost) !void {
        self.host = host;
    }
    pub fn stop(_: *ChatCap) void {}

    pub fn run(self: *ChatCap, arena: Allocator, command: Command) !aerogel.JsonRaw {
        switch (command) {
            .open => |args| {
                const prompt = std.mem.trim(u8, args.prompt, " \t\r\n");
                if (args.answer != null) {
                    const rt = self.host.environ_map.get("XDG_RUNTIME_DIR") orelse "/tmp";
                    const hpath = try std.fs.path.join(arena, &.{ rt, "md-chat-handoff.json" });
                    const payload = try std.json.Stringify.valueAlloc(arena, .{
                        .prompt = prompt,
                        .answer = args.answer,
                    }, .{});
                    const file = try std.Io.Dir.cwd().createFile(self.host.io, hpath, .{ .truncate = true, .permissions = .fromMode(0o600) });
                    defer file.close(self.host.io);
                    try file.writeStreamingAll(self.host.io, payload);
                    try aerogel.utils.spawnDetached(arena, &.{ "md-chat", "--handoff", hpath });
                    return .{ .text = "null" };
                }
                if (prompt.len == 0) return error.EmptyPrompt;
                try aerogel.utils.spawnDetached(arena, &.{ "md-chat", "--prompt", prompt });
                return .{ .text = "null" };
            },
        }
    }
};

pub fn includeApplication(entry: @import("md-shared").apps.Entry) bool {
    const name = entry.name;
    const id = entry.id;
    const exec = entry.exec;
    // Chromium can regenerate its shortcuts after the installer has run.
    // These viewers need their own Exec commands to load the app in Aerogel.
    if ((std.mem.eql(u8, name, "Font Viewer") or std.mem.eql(u8, name, "md-image-viewer") or
        std.mem.eql(u8, name, "Screen Recorder")) and
        std.mem.startsWith(u8, id, "chrome-") and
        std.mem.indexOf(u8, exec, "/aerogel/daemon-browser ") != null and
        std.mem.indexOf(u8, exec, " --app-id=") != null) return false;
    return true;
}
