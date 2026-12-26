//! What the page can ask of the system, exposed as aerogel compiled-in Zig
//! capabilities (`apps.*`, `open.url`, `chat.open`). `launch/src/host.ts` has
//! the TypeScript types.

const std = @import("std");
const Allocator = std.mem.Allocator;
const aerogel = @import("aerogel");
const provider_mod = @import("provider");
const Apps = @import("apps.zig").Apps;

const AppInfo = struct { id: []const u8, name: []const u8, generic: []const u8, keywords: []const u8, uses: u32 };

pub const AppsCap = struct {
    apps: *Apps,

    pub const Command = union(enum) {
        list,
        icons: struct { ids: []const []const u8 },
        launch: struct { id: []const u8 },
    };

    pub fn start(_: *AppsCap, _: aerogel.CapabilityHost) !void {}
    pub fn stop(_: *AppsCap) void {}

    pub fn run(self: *AppsCap, arena: Allocator, command: Command) !aerogel.JsonRaw {
        switch (command) {
            .list => {
                try self.apps.load();
                var list: std.ArrayList(AppInfo) = .empty;
                for (self.apps.entries.?.keys()) |id| {
                    const app = self.apps.get(id) orelse continue;
                    try list.append(arena, .{
                        .id = id,
                        .name = app.name,
                        .generic = app.generic,
                        .keywords = app.keywords,
                        .uses = self.apps.usage.map.get(id) orelse 0,
                    });
                }
                return .{ .text = try std.json.Stringify.valueAlloc(arena, list.items, .{}) };
            },
            .icons => |args| {
                var icons: std.json.ArrayHashMap([]const u8) = .{};
                for (args.ids) |id| {
                    const app = self.apps.get(id) orelse continue;
                    const url = self.apps.icons.find(arena, app.icon, "") orelse continue;
                    try icons.map.put(arena, id, url);
                }
                return .{ .text = try std.json.Stringify.valueAlloc(arena, icons, .{}) };
            },
            .launch => |args| {
                try self.apps.launch(arena, args.id);
                return .{ .text = "null" };
            },
        }
    }
};

pub const OpenCap = struct {
    pub const Command = union(enum) {
        url: struct { url: []const u8 },
    };

    pub fn start(_: *OpenCap, _: aerogel.CapabilityHost) !void {}
    pub fn stop(_: *OpenCap) void {}

    pub fn run(_: *OpenCap, arena: Allocator, command: Command) !void {
        switch (command) {
            .url => |args| {
                if (!isWebUrl(args.url)) return error.NotAWebAddress;
                try aerogel.utils.spawnDetached(arena, &.{ "xdg-open", args.url });
            },
        }
    }
};

pub const FilesCap = struct {
    pub const Command = union(enum) {
        open: struct { path: []const u8 },
    };

    pub fn start(_: *FilesCap, _: aerogel.CapabilityHost) !void {}
    pub fn stop(_: *FilesCap) void {}

    pub fn run(_: *FilesCap, arena: Allocator, command: Command) !void {
        switch (command) {
            .open => |args| {
                if (args.path.len == 0 or !std.fs.path.isAbsolute(args.path)) return error.InvalidPath;
                try aerogel.utils.spawnDetached(arena, &.{ "xdg-open", args.path });
            },
        }
    }
};

pub const ChatCap = struct {
    host: aerogel.CapabilityHost = undefined,
    config_arena: Allocator,
    provider: ?provider_mod.Provider = null,
    active_id: std.atomic.Value(u32) = .init(0),
    stopping: std.atomic.Value(bool) = .init(false),

    pub const Command = union(enum) {
        info,
        ask: struct { prompt: []const u8, id: u32 },
        open: struct { prompt: []const u8, answer: ?[]const u8 = null },
    };

    pub fn start(self: *ChatCap, host: aerogel.CapabilityHost) !void {
        self.host = host;
    }

    pub fn stop(self: *ChatCap) void {
        self.stopping.store(true, .release);
        self.active_id.store(0, .release);
    }

    // Resolve once on the app loop. The config must outlive the call and its worker.
    fn getProvider(self: *ChatCap) !provider_mod.Provider {
        if (self.provider == null) {
            self.provider = try provider_mod.Provider.load(self.config_arena, self.host.io, self.host.environ_map);
        }
        return self.provider.?;
    }

    const AskJob = struct {
        provider: provider_mod.Provider,
        cap: *ChatCap,
        id: u32,
        prompt: []u8,
    };

    fn onStream(ctx: *anyopaque, text: []const u8) bool {
        const job: *AskJob = @ptrCast(@alignCast(ctx));
        const cap = job.cap;
        if (cap.stopping.load(.acquire) or cap.active_id.load(.acquire) != job.id) return false;
        cap.host.channels.outbox.sendEvent("ai.delta", .{ .id = job.id, .text = text });
        return true;
    }

    fn runAsk(job: *AskJob) void {
        const cap = job.cap;
        const allocator = cap.host.allocator;
        const io = cap.host.io;
        defer {
            allocator.free(job.prompt);
            allocator.destroy(job);
        }

        if (cap.stopping.load(.acquire) or cap.active_id.load(.acquire) != job.id) return;

        const reply = job.provider.sendStreaming(
            allocator,
            io,
            job.prompt,
            &.{},
            provider_mod.inline_system_prompt,
            job,
            onStream,
        ) catch |err| {
            if (!cap.stopping.load(.acquire) and cap.active_id.load(.acquire) == job.id and err != error.Cancelled) {
                cap.host.channels.outbox.sendEvent("ai.error", .{ .id = job.id, .message = @errorName(err) });
            }
            return;
        };
        defer allocator.free(reply);

        if (!cap.stopping.load(.acquire) and cap.active_id.load(.acquire) == job.id) {
            cap.host.channels.outbox.sendEvent("ai.done", .{ .id = job.id });
        }
    }

    /// A missing `md-chat` is an error here, and so reaches the launcher's footer.
    pub fn run(self: *ChatCap, arena: Allocator, command: Command) !aerogel.JsonRaw {
        switch (command) {
            .info => {
                const provider = try self.getProvider();
                const Info = struct { provider: []const u8, model: []const u8 };
                return .{ .text = try std.json.Stringify.valueAlloc(arena, Info{
                    .provider = "NVIDIA NIM",
                    .model = provider.model,
                }, .{}) };
            },
            .ask => |args| {
                const prompt = std.mem.trim(u8, args.prompt, " \t\r\n");
                if (prompt.len == 0) return error.EmptyPrompt;
                self.active_id.store(args.id, .release);

                const job = try self.host.allocator.create(AskJob);
                errdefer self.host.allocator.destroy(job);
                const prompt_copy = try self.host.allocator.dupe(u8, prompt);
                errdefer self.host.allocator.free(prompt_copy);
                job.* = .{ .provider = try self.getProvider(), .cap = self, .id = args.id, .prompt = prompt_copy };

                const th = try std.Thread.spawn(.{}, runAsk, .{job});
                th.detach();
                return .{ .text = "{\"ok\":true}" };
            },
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

/// Only what a browser opens: xdg-open would also run handlers for files and other schemes.
pub fn isWebUrl(url: []const u8) bool {
    for (url) |ch| if (ch <= ' ' or ch == 0x7f) return false;
    const uri = std.Uri.parse(url) catch return false;
    return (std.mem.eql(u8, uri.scheme, "https") or std.mem.eql(u8, uri.scheme, "http")) and uri.host != null;
}
