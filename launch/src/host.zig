//! What the page can ask of the system, exposed as aerogel compiled-in Zig
//! capabilities (`apps.*`, `open.url`, `chat.open`). `launch/src/host.ts` has
//! the TypeScript types.

const std = @import("std");
const Allocator = std.mem.Allocator;
const aerogel = @import("aerogel");
pub const AppsCap = @import("md-shared").apps.AppsCap;
const ipc = @import("niri").ipc;
const windows = @import("windows.zig");
const isChromiumAppId = @import("tabs.zig").isChromiumAppId;

/// Opens web addresses in the browser that is already open, and brings its window into view.
pub const OpenCap = struct {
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
        // First, because Chromium puts the new tab in its last active window. It can't raise that
        // window itself: niri's activation token has often expired by the time a search is typed.
        if (self.socket_path) |path| focusBrowser(arena, self.io, path) catch |err| {
            std.debug.print("md-launch: can't focus the browser: {t}\n", .{err});
        };
        try self.shared.run(arena, command);
    }
};

fn focusBrowser(arena: Allocator, io: std.Io, socket_path: []const u8) !void {
    const reply = try ipc.sendRequest(arena, io, socket_path, "\"Windows\"", windows.MAX_REPLY_BYTES);
    const id = browserWindow(try windows.buildWindowList(arena, reply, "")) orelse return;
    try ipc.sendAction(io, socket_path, .{ .FocusWindow = .{ .id = id } });
}

/// The browser window used last; `list` has the most recently focused first.
pub fn browserWindow(list: []const windows.WindowInfo) ?u64 {
    for (list) |window| if (isChromiumAppId(window.appId)) return window.id;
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
    if ((std.mem.eql(u8, name, "Font Viewer") or std.mem.eql(u8, name, "md-image-viewer")) and
        std.mem.startsWith(u8, id, "chrome-") and
        std.mem.indexOf(u8, exec, "/aerogel/daemon-browser ") != null and
        std.mem.indexOf(u8, exec, " --app-id=") != null) return false;
    return true;
}
