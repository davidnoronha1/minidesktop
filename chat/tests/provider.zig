const std = @import("std");
const provider = @import("../src/provider.zig");

const alloc = std.testing.allocator;

test "math instructions match the two rendering surfaces" {
    const chat = provider.system_prompt;
    try std.testing.expect(std.mem.indexOf(u8, chat, "NEVER use \\[ ... \\] or \\( ... \\)") != null);
    try std.testing.expect(std.mem.indexOf(u8, chat, "$A = \\pi r^2$") != null);
    try std.testing.expect(std.mem.indexOf(u8, chat, "\n$$\n\\pi = \\frac{C}{d}\n$$\n") != null);

    const launcher = provider.inline_system_prompt;
    try std.testing.expect(std.mem.indexOf(u8, launcher, "NEVER use \\[ ... \\] or \\( ... \\)") != null);
    try std.testing.expect(std.mem.indexOf(u8, launcher, "```mermaid") != null);
    try std.testing.expect(std.mem.indexOf(u8, launcher, "```svg") != null);
    try std.testing.expect(std.mem.indexOf(u8, launcher, "$A = \\pi r^2$") != null);
}

fn capture(ctx: *anyopaque, _: []const u8) bool {
    const count: *usize = @ptrCast(@alignCast(ctx));
    count.* += 1;
    return true;
}

test "NIM streams visible deltas and skips metadata and reasoning" {
    var reader = std.Io.Reader.fixed(
        \\: heartbeat
        \\data: {"choices":[{"delta":{"reasoning_content":"hidden","content":null}}]}
        \\data: {"choices":[{"delta":{"content":"Hi"}}]}
        \\data: {"choices":[{"delta":{"content":"!"}}]}
        \\data: {"choices":[]}
        \\data: [DONE]
    );
    var count: usize = 0;
    const answer = try provider.readStream(alloc, &reader, &count, capture);
    defer alloc.free(answer);
    try std.testing.expectEqualStrings("Hi!", answer);
    try std.testing.expectEqual(2, count);
}

test "truncated streams and API errors do not become completed answers" {
    var count: usize = 0;
    var truncated = std.Io.Reader.fixed("data: {\"choices\":[]}\n");
    try std.testing.expectError(error.IncompleteResponse, provider.readStream(alloc, &truncated, &count, capture));
    var failed = std.Io.Reader.fixed("data: {\"error\":{\"message\":\"bad request\"}}\n");
    try std.testing.expectError(error.NvidiaRequestFailed, provider.readStream(alloc, &failed, &count, capture));
}
