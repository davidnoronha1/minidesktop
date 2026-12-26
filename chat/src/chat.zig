//! md-chat host: serves embedded UI, exposes `chat.init` / `chat.send` via
//! aerogel's compiled-in Zig Capability (returning JSON), and streams reply
//! events (`chat.delta`, `chat.done`, `chat.error`) over `bridge.outbox`.

const std = @import("std");
const aerogel = @import("aerogel");
const build_options = @import("build_options");
const provider_mod = @import("provider.zig");

const assets: []const aerogel.Asset = if (build_options.production) &.{
    .{ .path = "index.html", .bytes = @embedFile("chat_html") },
    .{ .path = "app.js", .bytes = @embedFile("chat_js") },
    .{ .path = "app.css", .bytes = @embedFile("chat_css") },
} else &.{};

pub const Options = struct {
    prompt: ?[]const u8 = null,
    handoff_path: ?[]const u8 = null,
    ui_dir: ?[]const u8 = null,
};

const Handoff = struct {
    prompt: ?[]const u8 = null,
    answer: ?[]const u8 = null,
};

const ChatCap = struct {
    host: aerogel.CapabilityHost = undefined,
    app: *aerogel.App = undefined,
    provider: provider_mod.Provider,
    initial_prompt: ?[]const u8 = null,
    initial_answer: ?[]const u8 = null,
    mutex: std.Io.Mutex = .init,
    history: std.ArrayList(provider_mod.Message) = .empty,
    busy: bool = false,

    pub const Command = union(enum) {
        init,
        send: struct { prompt: []const u8 },
    };

    const InitReply = struct {
        initialPrompt: ?[]const u8,
        initialAnswer: ?[]const u8,
        provider: []const u8,
        model: []const u8,
    };

    pub fn start(self: *ChatCap, host: aerogel.CapabilityHost) !void {
        self.host = host;
    }

    pub fn stop(_: *ChatCap) void {}

    pub fn run(self: *ChatCap, arena: std.mem.Allocator, command: Command) !aerogel.JsonRaw {
        switch (command) {
            .init => {
                const json = try std.json.Stringify.valueAlloc(arena, InitReply{
                    .initialPrompt = self.initial_prompt,
                    .initialAnswer = self.initial_answer,
                    .provider = "NVIDIA NIM",
                    .model = self.provider.model,
                }, .{});
                return .{ .text = json };
            },
            .send => |args| {
                const prompt = std.mem.trim(u8, args.prompt, " \t\r\n");
                if (prompt.len == 0) return error.EmptyPrompt;

                self.mutex.lockUncancelable(self.host.io);
                if (self.busy) {
                    self.mutex.unlock(self.host.io);
                    return error.Busy;
                }
                self.history.ensureUnusedCapacity(self.host.allocator, 2) catch |err| {
                    self.mutex.unlock(self.host.io);
                    return err;
                };
                self.busy = true;
                self.mutex.unlock(self.host.io);

                const prompt_copy = try self.host.allocator.dupe(u8, prompt);
                const job = try self.host.allocator.create(Job);
                job.* = .{ .cap = self, .prompt = prompt_copy };

                const th = std.Thread.spawn(.{}, runJob, .{job}) catch |err| {
                    self.host.allocator.free(prompt_copy);
                    self.host.allocator.destroy(job);
                    self.mutex.lockUncancelable(self.host.io);
                    self.busy = false;
                    self.mutex.unlock(self.host.io);
                    return err;
                };
                th.detach();
                return .{ .text = "{\"ok\":true}" };
            },
        }
    }
};

const Job = struct {
    cap: *ChatCap,
    prompt: []u8,
};

fn onStreamEvent(ctx: *anyopaque, text: []const u8) bool {
    const cap: *ChatCap = @ptrCast(@alignCast(ctx));
    const br = cap.app.bridge orelse return false;
    br.outbox.sendEvent("chat.delta", .{ .text = text });
    return true;
}

fn runJob(job: *Job) void {
    const cap = job.cap;
    const allocator = cap.host.allocator;
    const io = cap.host.io;
    defer {
        allocator.destroy(job);
        cap.mutex.lockUncancelable(io);
        cap.busy = false;
        cap.mutex.unlock(io);
    }

    const reply = cap.provider.sendStreaming(
        allocator,
        io,
        job.prompt,
        cap.history.items,
        provider_mod.system_prompt,
        cap,
        onStreamEvent,
    ) catch |err| {
        allocator.free(job.prompt);
        if (cap.app.bridge) |br| {
            br.outbox.sendEvent("chat.error", .{ .message = @errorName(err) });
        }
        return;
    };
    cap.history.appendAssumeCapacity(.{ .role = .user, .content = job.prompt });
    cap.history.appendAssumeCapacity(.{ .role = .assistant, .content = reply });
    if (cap.app.bridge) |br| {
        br.outbox.sendEvent("chat.done", .{});
    }
}

pub fn run(init: std.process.Init, opts: Options) !u8 {
    const arena = init.arena.allocator();
    const cfg = try provider_mod.Provider.load(arena, init.io, init.environ_map);

    var initial_prompt = opts.prompt;
    var initial_answer: ?[]const u8 = null;

    if (opts.handoff_path) |hpath| {
        if (std.Io.Dir.cwd().readFileAlloc(init.io, hpath, arena, .limited(2 * 1024 * 1024))) |data| {
            std.Io.Dir.cwd().deleteFile(init.io, hpath) catch {};
            if (std.json.parseFromSliceLeaky(Handoff, arena, data, .{ .ignore_unknown_fields = true })) |h| {
                if (h.prompt) |p| initial_prompt = p;
                if (h.answer) |a| initial_answer = a;
            } else |_| {}
        } else |_| {}
    }

    var cap: ChatCap = .{
        .provider = cfg,
        .initial_prompt = initial_prompt,
        .initial_answer = initial_answer,
    };
    defer {
        for (cap.history.items) |message| init.gpa.free(message.content);
        cap.history.deinit(init.gpa);
    }
    if (initial_prompt != null and initial_answer != null) {
        try cap.history.ensureUnusedCapacity(init.gpa, 2);
        cap.history.appendAssumeCapacity(.{ .role = .user, .content = try init.gpa.dupe(u8, initial_prompt.?) });
        cap.history.appendAssumeCapacity(.{ .role = .assistant, .content = try init.gpa.dupe(u8, initial_answer.?) });
    }

    var ui_dir: ?[:0]const u8 = null;
    if (opts.ui_dir) |dir| {
        ui_dir = std.Io.Dir.cwd().realPathFileAlloc(init.io, dir, arena) catch |err| {
            std.debug.print("md-chat: can't open {s}: {t}\n", .{ dir, err });
            return 1;
        };
    } else if (!build_options.production and init.environ_map.get("AEROGEL_DEV_URL") == null) {
        const default_dir = build_options.dev_ui_dir orelse return error.MissingDevUiDir;
        ui_dir = std.Io.Dir.cwd().realPathFileAlloc(init.io, default_dir, arena) catch |err| {
            std.debug.print("md-chat: can't open {s}: {t}\n", .{ default_dir, err });
            return 1;
        };
    }

    const app = try aerogel.App.init(init, .{
        .config = .{
            .appId = "md-chat",
            .appName = "md-chat",
            .port = aerogel.utils.freePort(init.io),
            .fileServer = true,
            .appDirectory = ui_dir,
            .permissions = .{
                .strictOrigin = true,
                .functions = &.{ "chat.init", "chat.send" },
                .csp = "default-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data: https:; font-src 'self' data:; connect-src 'self' ws://localhost:* ws://127.0.0.1:* http://localhost:* http://127.0.0.1:*;",
                .sandbox = .{ .enabled = false },
            },
        },
        .assets = if (ui_dir == null) assets else null,
        .watch_ui = ui_dir != null,
        .allow_embedded_package = false,
        .default_installer = false,
        .capabilities = &.{.init("chat", &cap)},
    });
    defer app.deinit();
    cap.app = app;

    _ = try app.runDesktopWindow(init, .{});
    return 0;
}
