//! niri's workspaces and windows, as an aerogel capability.

const std = @import("std");
const c = std.c;
const aerogel = @import("aerogel");
const icons_mod = aerogel.utils.icons;
pub const ipc = @import("ipc.zig");
pub const model = @import("model.zig");
const Model = model.Model;

/// Channels: `workspaces` and `windows`.
pub const Niri = struct {
    icons: *const icons_mod.Icons,
    host: aerogel.CapabilityHost = undefined,
    socket_path: []const u8 = undefined,
    app_icons: icons_mod.AppIcons = undefined,
    model: Model = undefined,
    events: ?std.Io.net.Stream = null,
    /// The part of a line read so far.
    pending: std.ArrayList(u8) = .empty,
    /// When to connect. At first, at once.
    at: ?i64 = 0,

    /// Those with a number take the id of a workspace or window.
    pub const Command = union(enum) {
        focus_workspace: u64,
        focus_window: u64,
        close_window: u64,
        maximize_window: u64,
        overview,
    };

    pub fn start(self: *Niri, host: aerogel.CapabilityHost) !void {
        self.host = host;
        self.socket_path = host.environ_map.get("NIRI_SOCKET") orelse return error.NoNiri;
        self.app_icons = .{ .allocator = host.allocator, .icons = self.icons };
        self.model = .init(host.allocator);
        try host.loop.add(.init(self));
    }

    pub fn stop(self: *Niri) void {
        self.host.loop.remove(self);
        if (self.events) |stream| stream.close(self.host.io);
        self.pending.deinit(self.host.allocator);
        self.model.deinit();
        self.app_icons.deinit();
    }

    pub fn run(self: *Niri, command: Command) !void {
        switch (command) {
            .focus_workspace => |id| try self.act(.{ .FocusWorkspace = .{ .reference = .{ .Id = id } } }),
            .focus_window => |id| try self.act(.{ .FocusWindow = .{ .id = id } }),
            .close_window => |id| try self.act(.{ .CloseWindow = .{ .id = id } }),
            .maximize_window => |id| {
                // MaximizeColumn acts on the focused one.
                try self.act(.{ .FocusWindow = .{ .id = id } });
                try self.act(.{ .MaximizeColumn = ipc.NoArgs{} });
            },
            .overview => try self.act(.{ .ToggleOverview = ipc.NoArgs{} }),
        }
    }

    fn act(self: *Niri, action: anytype) !void {
        try ipc.sendAction(self.host.io, self.socket_path, action);
    }

    pub fn pollfds(self: *const Niri) [1]std.posix.pollfd {
        const fd = if (self.events) |stream| stream.socket.handle else -1;
        return .{.{ .fd = fd, .events = std.posix.POLL.IN, .revents = 0 }};
    }

    pub fn deadline(self: *const Niri) ?i64 {
        return self.at;
    }

    pub fn step(self: *Niri, fds: []const std.posix.pollfd, now: i64) void {
        if (fds[0].revents != 0) self.readEvents() catch {
            self.events.?.close(self.host.io);
            self.events = null;
            self.at = now + 250;
        };
        if (now < self.at orelse return) return;
        self.at = null;
        self.connect() catch {
            self.at = now + 500;
        };
    }

    fn connect(self: *Niri) !void {
        const stream = try ipc.connect(self.host.io, self.socket_path);
        errdefer stream.close(self.host.io);
        try ipc.writeLine(self.host.io, stream, "\"EventStream\"");
        self.pending.clearRetainingCapacity();
        self.events = stream;
    }

    fn readEvents(self: *Niri) !void {
        var buf: [8192]u8 = undefined;
        const n = c.read(self.events.?.socket.handle, &buf, buf.len);
        if (n < 0 and c.errno(n) == .INTR) return;
        if (n <= 0) return error.Disconnected;
        try self.pending.appendSlice(self.host.allocator, buf[0..@intCast(n)]);

        var offset: usize = 0;
        while (std.mem.indexOfScalarPos(u8, self.pending.items, offset, '\n')) |nl| {
            const line = self.pending.items[offset..nl];
            offset = nl + 1;
            const dirty = self.model.applyEventLine(line, &self.app_icons) catch continue;
            if (dirty.workspaces) self.host.publish("workspaces", self.model.workspaces.items);
            if (dirty.windows) self.host.publish("windows", self.model.windows.items);
        }
        self.pending.replaceRangeAssumeCapacity(0, offset, "");
    }
};

/// Spawn fixed, host-selected commands through the compositor. Register only the actions
/// the app needs. No page-supplied program or arguments are accepted.
pub fn Actions(comptime commands: anytype) type {
    return struct {
        const Self = @This();
        pub const Command = @TypeOf(commands).Command;
        io: std.Io = undefined,
        socket_path: []const u8 = undefined,

        pub fn start(self: *Self, host: aerogel.CapabilityHost) !void {
            self.io = host.io;
            self.socket_path = host.environ_map.get("NIRI_SOCKET") orelse return error.NoNiri;
        }
        pub fn stop(_: *Self) void {}
        pub fn run(self: *Self, command: Command) !void {
            const argv = commands.argv(command);
            try ipc.sendAction(self.io, self.socket_path, .{ .Spawn = .{ .command = argv } });
        }
    };
}

pub const SessionCommands = struct {
    lock: []const []const u8 = &.{ "swaylock", "-f" },
    pub const Command = union(enum) { lock, @"suspend", logout, reboot, poweroff };
    pub fn argv(self: SessionCommands, cmd: Command) []const []const u8 {
        return switch (cmd) {
            .lock => self.lock,
            .@"suspend" => &.{ "loginctl", "suspend" },
            .logout => &.{ "niri", "msg", "action", "quit", "-s" },
            .reboot => &.{ "loginctl", "reboot" },
            .poweroff => &.{ "loginctl", "poweroff" },
        };
    }
};
pub const Session = Actions(SessionCommands{});
