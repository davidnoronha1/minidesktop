//! Handing a question, or a conversation begun elsewhere, to md-chat's window.

const std = @import("std");
const Allocator = std.mem.Allocator;
const aerogel = @import("aerogel");

pub const ChatWindowCap = struct {
    host: aerogel.CapabilityHost = undefined,
    pub const Command = union(enum) {
        open: struct { prompt: []const u8, answer: ?[]const u8 = null },
    };
    pub fn start(self: *ChatWindowCap, host: aerogel.CapabilityHost) !void {
        self.host = host;
    }
    pub fn stop(_: *ChatWindowCap) void {}

    pub fn run(self: *ChatWindowCap, arena: Allocator, command: Command) !aerogel.JsonRaw {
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

const testing = std.testing;

test "chat window: refuses an empty prompt" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var cap: ChatWindowCap = .{};
    try testing.expectError(error.EmptyPrompt, cap.run(arena.allocator(), .{ .open = .{ .prompt = "   " } }));
}
