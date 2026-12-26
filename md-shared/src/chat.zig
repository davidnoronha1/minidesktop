//! Streaming chat completions over HTTP/SSE. Credentials and instructions are host-owned.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Host = @import("aerogel").CapabilityHost;

pub const Message = struct {
    role: enum { system, user, assistant },
    content: []const u8,
};

pub const Hooks = struct {
    on_status: ?*const fn (ctx: *anyopaque, stage: []const u8, message: []const u8) void = null,
    on_reasoning: ?*const fn (ctx: *anyopaque, text: []const u8) bool = null,
};

pub const Provider = struct {
    model: []const u8 = "nvidia/nemotron-3.5-lightning-30b-a3b",
    api_key: ?[]const u8 = null,
    endpoint: []const u8 = nim_endpoint,
    /// Disabled by default so Nemotron / Qwen-style models answer quickly without hidden reasoning.
    enable_thinking: bool = false,

    pub const nim_endpoint = "https://integrate.api.nvidia.com/v1/chat/completions";

    pub fn sendStreaming(self: Provider, allocator: Allocator, io: std.Io, prompt: []const u8, history: []const Message, instructions: []const u8, ctx: *anyopaque, on_delta: Delta) ![]u8 {
        return self.sendStreamingWithHooks(allocator, io, prompt, history, instructions, ctx, on_delta, .{});
    }

    pub fn sendStreamingWithHooks(
        self: Provider,
        allocator: Allocator,
        io: std.Io,
        prompt: []const u8,
        history: []const Message,
        instructions: []const u8,
        ctx: *anyopaque,
        on_delta: Delta,
        hooks: Hooks,
    ) ![]u8 {
        const key = self.api_key orelse return error.MissingNvidiaApiKey;
        if (key.len == 0 or std.mem.indexOfAny(u8, key, "\r\n") != null) return error.InvalidNvidiaApiKey;
        const auth = try std.mem.concat(allocator, u8, &.{ "Bearer ", key });
        defer allocator.free(auth);
        const messages = try allocator.alloc(Message, history.len + 2);
        defer allocator.free(messages);
        messages[0] = .{ .role = .system, .content = instructions };
        @memcpy(messages[1..][0..history.len], history);
        messages[messages.len - 1] = .{ .role = .user, .content = prompt };
        const body = try std.json.Stringify.valueAlloc(allocator, .{
            .model = self.model,
            .messages = messages,
            .stream = true,
            .chat_template_kwargs = .{ .enable_thinking = self.enable_thinking },
        }, .{});
        defer allocator.free(body);

        const uri = try std.Uri.parse(self.endpoint);
        if (hooks.on_status) |cb| {
            var buf: [192]u8 = undefined;
            const host_text = if (uri.host) |h| switch (h) {
                .raw => |s| s,
                .percent_encoded => |s| s,
            } else "provider";
            const msg = std.fmt.bufPrint(&buf, "Connecting to {s}…", .{host_text}) catch "Connecting…";
            cb(ctx, "connecting", msg);
        }

        var client: std.http.Client = .{ .allocator = allocator, .io = io };
        defer client.deinit();
        var request = try client.request(.POST, uri, .{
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

        if (hooks.on_status) |cb| cb(ctx, "sending", "Sending request — waiting for response…");
        try request.sendBodyComplete(body);
        var response = try request.receiveHead(&.{});
        const status_code = @backingInt(response.head.status);
        switch (status_code) {
            200 => {},
            401, 403 => {
                if (hooks.on_status) |cb| cb(ctx, "error", "Authentication failed (check API key)");
                return error.NvidiaAuthenticationFailed;
            },
            404 => {
                if (hooks.on_status) |cb| cb(ctx, "error", "Model or endpoint not found (HTTP 404)");
                return error.ModelNotFound;
            },
            429 => {
                if (hooks.on_status) |cb| cb(ctx, "error", "Rate limited by provider (HTTP 429)");
                return error.RateLimited;
            },
            else => {
                if (hooks.on_status) |cb| {
                    var buf: [96]u8 = undefined;
                    const msg = std.fmt.bufPrint(&buf, "Provider returned HTTP {d}", .{status_code}) catch "Provider request failed";
                    cb(ctx, "error", msg);
                }
                return error.NvidiaRequestFailed;
            },
        }
        if (hooks.on_status) |cb| cb(ctx, "waiting", "Connected — waiting for first token…");
        var buffer: [64 * 1024]u8 = undefined;
        return readStreamWithHooks(allocator, response.reader(&buffer), ctx, on_delta, hooks);
    }
};

const Delta = *const fn (*anyopaque, []const u8) bool;

pub fn readStream(allocator: Allocator, reader: *std.Io.Reader, ctx: *anyopaque, on_delta: Delta) ![]u8 {
    return readStreamWithHooks(allocator, reader, ctx, on_delta, .{});
}

pub fn readStreamWithHooks(allocator: Allocator, reader: *std.Io.Reader, ctx: *anyopaque, on_delta: Delta, hooks: Hooks) ![]u8 {
    const Choice = struct {
        delta: struct {
            content: ?[]const u8 = null,
            reasoning_content: ?[]const u8 = null,
            reasoning: ?[]const u8 = null,
        },
    };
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
        if (frame.value.@"error") |err_val| {
            if (hooks.on_status) |cb| {
                const msg: ?[]const u8 = switch (err_val) {
                    .string => |s| s,
                    .object => |obj| if (obj.get("message")) |m| switch (m) {
                        .string => |s| s,
                        else => null,
                    } else null,
                    else => null,
                };
                if (msg) |m| if (m.len > 0) cb(ctx, "error", m);
            }
            return error.NvidiaRequestFailed;
        }
        if (frame.value.choices.len == 0) continue;
        const d = frame.value.choices[0].delta;
        if (d.reasoning_content orelse d.reasoning) |reasoning| {
            if (reasoning.len > 0) {
                if (hooks.on_reasoning) |cb| {
                    if (!cb(ctx, reasoning)) return error.Cancelled;
                }
            }
        }
        const text = d.content orelse continue;
        if (text.len == 0) continue;
        if (!on_delta(ctx, text)) return error.Cancelled;
        try answer.appendSlice(allocator, text);
    }
    return error.IncompleteResponse;
}

/// In conversation mode retain successful turns and reject overlapping sends.
/// In replace mode each prompt is independent and supersedes its predecessor.
pub const Capability = struct {
    instructions: []const u8,
    provider: Provider = .{},
    provider_name: []const u8 = "NVIDIA NIM",
    load: ?*const fn (Allocator, std.Io, *const std.process.Environ.Map) anyerror!Provider = null,
    mode: enum { conversation, replace } = .conversation,
    initial_prompt: ?[]const u8 = null,
    initial_answer: ?[]const u8 = null,

    host: Host = undefined,
    config: std.heap.ArenaAllocator = undefined,
    history: std.ArrayList(Message) = .empty,
    future: ?std.Io.Future(void) = null,
    busy: std.atomic.Value(bool) = .init(false),
    cancelled: std.atomic.Value(bool) = .init(false),
    id: u32 = 0,
    last_error_buf: [256]u8 = undefined,
    last_error_len: usize = 0,
    reasoning_buf: [240]u8 = undefined,
    reasoning_len: usize = 0,
    reasoning_emitted: bool = false,
    last_reasoning_ns: i96 = 0,

    pub const Command = union(enum) {
        init,
        send: struct { prompt: []const u8, id: u32 = 0 },
        cancel: struct { id: ?u32 = null },
    };

    pub fn start(self: *Capability, host: Host) !void {
        self.host = host;
        self.config = .init(host.allocator);
        if (self.mode == .conversation and self.initial_prompt != null and self.initial_answer != null) {
            try self.history.appendSlice(host.allocator, &.{
                .{ .role = .user, .content = self.initial_prompt.? },
                .{ .role = .assistant, .content = self.initial_answer.? },
            });
        }
    }

    fn cancel(self: *Capability) void {
        self.cancelled.store(true, .release);
        if (self.future) |*f| f.cancel(self.host.io);
        self.future = null;
    }

    pub fn stop(self: *Capability) void {
        self.cancel();
        const borrowed: usize = if (self.mode == .conversation and self.initial_prompt != null and self.initial_answer != null) 2 else 0;
        for (self.history.items[borrowed..]) |m| self.host.allocator.free(m.content);
        self.history.deinit(self.host.allocator);
        self.config.deinit();
    }

    pub fn run(self: *Capability, arena: Allocator, cmd: Command) !@import("aerogel").JsonRaw {
        if (cmd == .cancel) {
            if (cmd.cancel.id == null or cmd.cancel.id.? == self.id) self.cancel();
            return .{ .text = "null" };
        }
        if (self.load) |loader| {
            self.provider = try loader(self.config.allocator(), self.host.io, self.host.environ_map);
            self.load = null;
        }
        if (cmd == .init) return .{ .text = try std.json.Stringify.valueAlloc(arena, .{
            .provider = self.provider_name,
            .model = self.provider.model,
            .initialPrompt = self.initial_prompt,
            .initialAnswer = self.initial_answer,
        }, .{}) };
        const text = std.mem.trim(u8, cmd.send.prompt, " \t\r\n");
        if (text.len == 0) return error.EmptyPrompt;
        if (self.mode == .conversation and self.busy.load(.acquire)) return error.Busy;
        self.cancel();
        const allocator = self.host.allocator;
        if (self.mode == .conversation) try self.history.ensureUnusedCapacity(allocator, 2);
        const prompt = try allocator.dupe(u8, text);
        errdefer allocator.free(prompt);
        self.id = cmd.send.id;
        self.cancelled.store(false, .release);
        self.busy.store(true, .release);
        errdefer self.busy.store(false, .release);
        self.future = try self.host.io.concurrent(work, .{ self, prompt });
        return .{ .text = "{\"ok\":true}" };
    }

    fn event(self: *Capability, suffix: []const u8, value: anytype) void {
        const name = std.mem.concat(self.host.allocator, u8, &.{ self.host.name, ".", suffix }) catch return;
        defer self.host.allocator.free(name);
        self.host.channels.outbox.sendEvent(name, value);
    }

    fn status(ctx: *anyopaque, stage: []const u8, message: []const u8) void {
        const self: *Capability = @ptrCast(@alignCast(ctx));
        if (self.cancelled.load(.acquire)) return;
        if (std.mem.eql(u8, stage, "error")) {
            const n = @min(message.len, self.last_error_buf.len);
            @memcpy(self.last_error_buf[0..n], message[0..n]);
            self.last_error_len = n;
        }
        self.event("status", .{ .id = self.id, .stage = stage, .message = message });
    }

    fn reasoning(ctx: *anyopaque, text: []const u8) bool {
        const self: *Capability = @ptrCast(@alignCast(ctx));
        if (self.cancelled.load(.acquire)) return false;

        // Maintain a rolling tail snippet so the UI can show live thinking progress.
        const max_len = self.reasoning_buf.len;
        if (text.len >= max_len) {
            @memcpy(&self.reasoning_buf, text[text.len - max_len ..]);
            self.reasoning_len = max_len;
        } else {
            const total = self.reasoning_len + text.len;
            if (total > max_len) {
                const drop = total - max_len;
                std.mem.copyForwards(u8, self.reasoning_buf[0 .. self.reasoning_len - drop], self.reasoning_buf[drop..self.reasoning_len]);
                self.reasoning_len -= drop;
            }
            @memcpy(self.reasoning_buf[self.reasoning_len..][0..text.len], text);
            self.reasoning_len += text.len;
        }

        const now_ns = std.Io.Clock.Timestamp.now(self.host.io, .awake).raw.nanoseconds;
        if (!self.reasoning_emitted or now_ns - self.last_reasoning_ns >= 180 * std.time.ns_per_ms) {
            self.reasoning_emitted = true;
            self.last_reasoning_ns = now_ns;
            const snippet = std.mem.trim(u8, self.reasoning_buf[0..self.reasoning_len], " \t\r\n");
            self.event("status", .{ .id = self.id, .stage = "reasoning", .message = "Reasoning…", .detail = snippet });
        }
        return true;
    }

    fn delta(ctx: *anyopaque, text: []const u8) bool {
        const self: *Capability = @ptrCast(@alignCast(ctx));
        if (self.cancelled.load(.acquire)) return false;
        self.event("delta", .{ .id = self.id, .text = text });
        return true;
    }

    fn work(self: *Capability, prompt: []u8) void {
        const a = self.host.allocator;
        defer self.busy.store(false, .release);
        self.last_error_len = 0;
        self.reasoning_len = 0;
        self.reasoning_emitted = false;
        self.last_reasoning_ns = 0;
        const reply = self.provider.sendStreamingWithHooks(
            a,
            self.host.io,
            prompt,
            self.history.items,
            self.instructions,
            self,
            delta,
            .{ .on_status = status, .on_reasoning = reasoning },
        ) catch |err| {
            a.free(prompt);
            if (!self.cancelled.load(.acquire)) {
                const msg = if (self.last_error_len > 0) self.last_error_buf[0..self.last_error_len] else @errorName(err);
                self.event("error", .{ .id = self.id, .message = msg });
            }
            return;
        };
        const cancelled = self.cancelled.load(.acquire);
        if (self.mode == .conversation and !cancelled) {
            self.history.appendAssumeCapacity(.{ .role = .user, .content = prompt });
            self.history.appendAssumeCapacity(.{ .role = .assistant, .content = reply });
        } else {
            a.free(prompt);
            a.free(reply);
        }
        if (!cancelled) self.event("done", .{ .id = self.id });
    }
};
