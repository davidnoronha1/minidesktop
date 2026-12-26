//! Page side of a one-shot dialog. The caller owns the model and decides how to
//! render a snapshot and commit the first answer (including timeout policy).
const std = @import("std");
const Host = @import("aerogel").CapabilityHost;
const Raw = @import("aerogel").JsonRaw;

pub fn Dialog(comptime Model: type) type {
    return struct {
        const Self = @This();
        model: *Model,
        sensitive: bool = false,

        pub const Command = union(enum) {
            spec,
            submit: struct { values: []const []const u8 = &.{} },
            cancel,
        };

        pub fn start(_: *Self, _: Host) !void {}
        pub fn stop(_: *Self) void {}

        pub fn run(self: *Self, arena: std.mem.Allocator, command: Command) !Raw {
            switch (command) {
                .spec => return .{ .text = try std.json.Stringify.valueAlloc(arena, self.model.snapshot(), .{}) },
                .submit => |args| {
                    // The bridge lends the command its decoded JSON strings until run returns.
                    defer if (self.sensitive) {
                        for (args.values) |value| std.crypto.secureZero(u8, @constCast(value));
                    };
                    try self.model.answer(args.values);
                },
                .cancel => try self.model.answer(null),
            }
            return .{ .text = "null" };
        }
    };
}
