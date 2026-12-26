const std = @import("std");
const provider = @import("md-shared").provider;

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

test "readStreamWithHooks reports reasoning tokens and provider error messages" {
    const State = struct {
        deltas: usize = 0,
        reasoning_len: usize = 0,
        status_stage: []const u8 = "",
        status_buf: [64]u8 = undefined,
        status_len: usize = 0,
        fn onDelta(ctx: *anyopaque, _: []const u8) bool {
            const s: *@This() = @ptrCast(@alignCast(ctx));
            s.deltas += 1;
            return true;
        }
        fn onReasoning(ctx: *anyopaque, text: []const u8) bool {
            const s: *@This() = @ptrCast(@alignCast(ctx));
            s.reasoning_len += text.len;
            return true;
        }
        fn onStatus(ctx: *anyopaque, stage: []const u8, msg: []const u8) void {
            const s: *@This() = @ptrCast(@alignCast(ctx));
            s.status_stage = stage;
            const n = @min(msg.len, s.status_buf.len);
            @memcpy(s.status_buf[0..n], msg[0..n]);
            s.status_len = n;
        }
    };

    var st: State = .{};
    var reader = std.Io.Reader.fixed(
        \\data: {"choices":[{"delta":{"reasoning_content":"step 1","content":null}}]}
        \\data: {"choices":[{"delta":{"content":"Done"}}]}
        \\data: [DONE]
    );
    const answer = try provider.readStreamWithHooks(alloc, &reader, &st, State.onDelta, .{
        .on_reasoning = State.onReasoning,
        .on_status = State.onStatus,
    });
    defer alloc.free(answer);
    try std.testing.expectEqualStrings("Done", answer);
    try std.testing.expectEqual(@as(usize, 6), st.reasoning_len);
    try std.testing.expectEqual(@as(usize, 1), st.deltas);

    var err_reader = std.Io.Reader.fixed("data: {\"error\":{\"message\":\"quota exceeded\"}}\n");
    try std.testing.expectError(
        error.NvidiaRequestFailed,
        provider.readStreamWithHooks(alloc, &err_reader, &st, State.onDelta, .{ .on_status = State.onStatus }),
    );
    try std.testing.expectEqualStrings("error", st.status_stage);
    try std.testing.expectEqualStrings("quota exceeded", st.status_buf[0..st.status_len]);
}
