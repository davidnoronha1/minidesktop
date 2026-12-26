//! What an app gives a capability, without the app: a loop and the channels.

const std = @import("std");
const aerogel = @import("aerogel");
const Channels = @typeInfo(@FieldType(aerogel.CapabilityHost, "channels")).pointer.child;
const Outbox = @typeInfo(@FieldType(Channels, "outbox")).pointer.child;

const alloc = std.testing.allocator;
const io = std.testing.io;

pub const TestApp = struct {
    env: std.process.Environ.Map,
    loop: aerogel.Tasks,
    outbox: Outbox,
    channels: Channels,

    pub fn init(self: *TestApp) !void {
        self.env = .init(alloc);
        self.loop = try .init(alloc, io);
        self.outbox = .{ .allocator = alloc, .io = io };
        self.channels = .{ .allocator = alloc, .io = io, .loop = &self.loop, .outbox = &self.outbox };
    }

    /// After the capabilities have stopped.
    pub fn deinit(self: *TestApp) void {
        self.channels.deinit();
        self.loop.deinit();
        self.outbox.deinit();
        self.env.deinit();
    }

    pub fn host(self: *TestApp, name: []const u8) aerogel.CapabilityHost {
        return .{
            .allocator = alloc,
            .io = io,
            .environ_map = &self.env,
            .loop = &self.loop,
            .name = name,
            .channels = &self.channels,
        };
    }

    pub fn expectChannels(self: *TestApp, json: []const u8) !void {
        const all = try self.channels.all(alloc);
        defer alloc.free(all);
        try std.testing.expectEqualStrings(json, all);
    }

    /// Until the channels' JSON has `text`, or lacks it if not `present`. Calls `other.serve()` meanwhile.
    pub fn waitFor(self: *TestApp, other: anytype, text: []const u8, present: bool) !void {
        for (0..500) |_| {
            if (@TypeOf(other) == @TypeOf(null)) try io.sleep(.fromMilliseconds(10), .awake) else other.serve();
            const all = try self.channels.all(alloc);
            defer alloc.free(all);
            if ((std.mem.find(u8, all, text) != null) == present) return;
        }
        const all = try self.channels.all(alloc);
        defer alloc.free(all);
        std.debug.print("waited for {s}\nthe channels are {s}\n", .{ text, all });
        return error.Timeout;
    }
};
