//! Shared NVIDIA NIM chat completions client for md-chat and md-launch.
const std = @import("std");
const Allocator = std.mem.Allocator;

const math_instructions =
    \\For KaTeX math, NEVER use \[ ... \] or \( ... \) delimiters.
    \\Use $ ... $ for inline math, e.g. $A = \pi r^2$.
    \\Use $$ ... $$ for display math, e.g. $$\pi = \frac{C}{d}$$.
    \\In your answer, put each display delimiter on its own line:
    \\$$
    \\\pi = \frac{C}{d}
    \\$$
    \\
    \\
;

pub const system_prompt =
    \\You are answering inside md-chat, a rich desktop Markdown viewer.
    \\Use rich GitHub-Flavored Markdown, tables, images, and concrete runnable
    \\examples when helpful. Always tag fenced code blocks with their language
    \\(e.g. ```zig). Use ```mermaid fences for Mermaid diagrams and ```svg fences
    \\(or inline <svg>) for live vector graphics or CSS/SMIL animations.
    \\
    ++ math_instructions;

pub const inline_system_prompt =
    \\You are answering inline inside md-launch, a compact rich Markdown panel.
    \\Keep the answer concise and easy to scan, using the same rich features as
    \\md-chat when genuinely helpful: language-tagged code blocks, ```mermaid
    \\diagrams, ```svg graphics/animations, tables, and KaTeX math.
    \\
    ++ math_instructions;

pub const Message = struct {
    role: enum { system, user, assistant },
    content: []const u8,
};

pub const Provider = struct {
    model: []const u8 = "nvidia/nemotron-3.5-lightning-30b-a3b",
    api_key: ?[]const u8 = null,
    endpoint: []const u8 = nim_endpoint,

    const nim_endpoint = "https://integrate.api.nvidia.com/v1/chat/completions";

    // Both hosts keep this arena alive for the process lifetime.
    pub fn load(arena: Allocator, io: std.Io, env: *const std.process.Environ.Map) !Provider {
        var config: Provider = .{};
        if (env.get("HOME")) |home| {
            const path = try std.fs.path.join(arena, &.{ home, ".config", "md-chat", "provider.json" });
            const data = std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(64 * 1024)) catch |err| switch (err) {
                error.FileNotFound => null,
                else => return err,
            };
            if (data) |bytes| config = try std.json.parseFromSliceLeaky(Provider, arena, bytes, .{ .ignore_unknown_fields = true });
        }
        if (config.api_key == null and std.mem.eql(u8, config.endpoint, nim_endpoint))
            config.api_key = env.get("NVIDIA_API_KEY");
        return config;
    }

    pub fn sendStreaming(self: Provider, allocator: Allocator, io: std.Io, prompt: []const u8, history: []const Message, instructions: []const u8, ctx: *anyopaque, on_delta: Delta) ![]u8 {
        const key = self.api_key orelse return error.MissingNvidiaApiKey;
        if (key.len == 0 or std.mem.indexOfAny(u8, key, "\r\n") != null) return error.InvalidNvidiaApiKey;
        const auth = try std.mem.concat(allocator, u8, &.{ "Bearer ", key });
        defer allocator.free(auth);
        const messages = try allocator.alloc(Message, history.len + 2);
        defer allocator.free(messages);
        messages[0] = .{ .role = .system, .content = instructions };
        @memcpy(messages[1..][0..history.len], history);
        messages[messages.len - 1] = .{ .role = .user, .content = prompt };
        const body = try std.json.Stringify.valueAlloc(allocator, .{ .model = self.model, .messages = messages, .stream = true }, .{});
        defer allocator.free(body);

        var client: std.http.Client = .{ .allocator = allocator, .io = io };
        defer client.deinit();
        var request = try client.request(.POST, try std.Uri.parse(self.endpoint), .{
            .redirect_behavior = .unhandled,
            .keep_alive = false,
            .headers = .{
                .authorization = .{ .override = auth },
                .content_type = .{ .override = "application/json" },
                .accept_encoding = .omit,
            },
            .extra_headers = &.{.{ .name = "Accept", .value = "text/event-stream" }},
        });
        defer request.deinit();
        try request.sendBodyComplete(body);
        var response = try request.receiveHead(&.{});
        switch (@backingInt(response.head.status)) {
            200 => {},
            401, 403 => return error.NvidiaAuthenticationFailed,
            404 => return error.ModelNotFound,
            429 => return error.RateLimited,
            else => return error.NvidiaRequestFailed,
        }
        var buffer: [64 * 1024]u8 = undefined;
        return readStream(allocator, response.reader(&buffer), ctx, on_delta);
    }
};

const Delta = *const fn (*anyopaque, []const u8) bool;

pub fn readStream(allocator: Allocator, reader: *std.Io.Reader, ctx: *anyopaque, on_delta: Delta) ![]u8 {
    const Choice = struct { delta: struct { content: ?[]const u8 = null } };
    const Frame = struct { choices: []const Choice = &.{}, @"error": ?std.json.Value = null };
    var answer: std.ArrayList(u8) = .empty;
    defer answer.deinit(allocator);
    while (try reader.takeDelimiter('\n')) |line| {
        if (!std.mem.startsWith(u8, line, "data:")) continue;
        const data = std.mem.trim(u8, line[5..], " \t\r");
        if (std.mem.eql(u8, data, "[DONE]")) {
            if (answer.items.len == 0) return error.EmptyReply;
            return answer.toOwnedSlice(allocator);
        }
        const frame = try std.json.parseFromSlice(Frame, allocator, data, .{ .ignore_unknown_fields = true });
        defer frame.deinit();
        if (frame.value.@"error" != null) return error.NvidiaRequestFailed;
        if (frame.value.choices.len == 0) continue;
        const text = frame.value.choices[0].delta.content orelse continue;
        if (text.len == 0) continue;
        if (!on_delta(ctx, text)) return error.Cancelled;
        try answer.appendSlice(allocator, text);
    }
    return error.IncompleteResponse;
}
