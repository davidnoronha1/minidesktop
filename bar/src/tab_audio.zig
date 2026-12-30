//! The sound of Chromium's tabs, through launch/chromium-tabs and the aerogel daemon's hub.
//! PipeWire sees all of Chromium as one stream.

const std = @import("std");
const Allocator = std.mem.Allocator;
const aerogel = @import("aerogel");

const channel = "tab-audio";

pub const TabAudio = struct {
    environ_map: *const std.process.Environ.Map = undefined,

    pub const Command = union(enum) {
        /// The tabs with sound, as the extension lists them. The panel asks while it is open.
        list,
        volume: struct { id: i64, percent: u8 },
        mute: struct { id: i64, muted: bool },
    };

    pub fn start(self: *TabAudio, host: aerogel.CapabilityHost) !void {
        self.environ_map = host.environ_map;
    }

    pub fn stop(_: *TabAudio) void {}

    pub fn run(self: *TabAudio, arena: Allocator, command: Command) !aerogel.JsonRaw {
        switch (command) {
            .list => return .{ .text = self.list(arena) catch "[]" },
            .volume => |args| try self.send(arena, .{ .action = "volume", .tabId = args.id, .percent = args.percent }),
            .mute => |args| try self.send(arena, .{ .action = "mute", .tabId = args.id, .muted = args.muted }),
        }
        return .{ .text = "null" };
    }

    fn list(self: *TabAudio, arena: Allocator) ![]const u8 {
        const reply = try aerogel.client.hubGet(arena, self.environ_map, null, channel);
        const result = reply.value.result orelse return error.NoHub;
        // The hub keeps the last list after Chromium has closed.
        if (!(result.connected orelse false)) return error.NotConnected;
        const tabs = result.value orelse return error.NoTabs;
        if (tabs != .array) return error.NoTabs;
        return std.json.Stringify.valueAlloc(arena, tabs, .{});
    }

    fn send(self: *TabAudio, arena: Allocator, message: anytype) !void {
        const json = try std.json.Stringify.valueAlloc(arena, message, .{});
        const reply = try aerogel.client.hubSend(arena, self.environ_map, null, channel, json);
        if (reply.value.@"error" != null) return error.HubRefused;
    }
};
