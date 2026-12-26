//! One pending folder choice per capability. A choice is a path, never an implicit file grant.
const std = @import("std");
const desktop = @import("desktop_actions.zig");
const Host = @import("aerogel").CapabilityHost;

pub const Picker = struct {
    tools: []const desktop.Tool = &desktop.default_tools,
    title: []const u8 = "Choose a folder",
    host: Host = undefined,
    busy: std.atomic.Value(bool) = .init(false),
    future: ?std.Io.Future(void) = null,

    pub const Command = union(enum) { pickFolder: struct { id: u32 } };
    pub fn start(self: *Picker, host: Host) !void {
        self.host = host;
    }
    pub fn stop(self: *Picker) void {
        if (self.future) |*f| f.cancel(self.host.io);
        self.future = null;
    }
    pub fn run(self: *Picker, cmd: Command) !void {
        if (self.busy.swap(true, .acq_rel)) return error.Busy;
        errdefer self.busy.store(false, .release);
        if (self.future) |*f| f.await(self.host.io);
        self.future = try self.host.io.concurrent(work, .{ self, cmd.pickFolder.id });
    }
    fn work(self: *Picker, id: u32) void {
        defer self.busy.store(false, .release);
        const a = self.host.allocator;
        const topic = std.mem.concat(a, u8, &.{ self.host.name, ".result" }) catch return;
        defer a.free(topic);
        const path = desktop.pickFolder(a, self.host.io, self.title, self.tools, self.host.environ_map.get("HOME") orelse "/") catch |err| {
            self.host.channels.outbox.sendEvent(topic, .{ .id = id, .@"error" = @errorName(err) });
            return;
        };
        defer if (path) |p| a.free(p);
        self.host.channels.outbox.sendEvent(topic, .{ .id = id, .path = path });
    }
};
