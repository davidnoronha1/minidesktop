//! One dialog, from opening its window to exiting.
//!
//! md-dialog serves the page itself from an in-process aerogel app, and the shared aerogel daemon
//! opens a window on it. Requests, stdin and the timeout are all handled on the app's loop. The
//! first of them to end the dialog has the process write the answer and exit, which also closes
//! the window: the daemon closes it when the launcher's connection drops.

const std = @import("std");
const Allocator = std.mem.Allocator;
const aerogel = @import("aerogel");
const build_options = @import("build_options");
const spec = @import("spec.zig");

const page_html = if (build_options.production) @embedFile("dialog_html") else "";

const js_mime = "text/javascript; charset=utf-8";
const css_mime = "text/css; charset=utf-8";
const Asset = struct { path: []const u8, mime: []const u8, body: []const u8 };

/// Built frontend assets (embedded in production builds only).
const assets: []const Asset = if (build_options.production) &.{
    .{ .path = "/app.js", .mime = js_mime, .body = @embedFile("dialog_js") },
    .{ .path = "/app.css", .mime = css_mime, .body = @embedFile("dialog_css") },
} else &.{};

/// The file chooser browses the whole filesystem through aerogel's built-in fs functions.
/// It never reads or writes a file.
const fs_functions = [_][]const u8{ "fs_roots", "fs_stat", "fs_list", "fs_mkdir" };
const fs_roots = [_]aerogel.builtin_fs.Root{.{ .path = "/", .access = .read_write }};

pub const Outcome = union(enum) {
    /// The line for stdout, if this mode prints one.
    ok: ?[]u8,
    cancel,
    timeout,

    fn exitCode(self: Outcome) spec.ExitCode {
        return switch (self) {
            .ok => .ok,
            .cancel => .cancel,
            .timeout => .timeout,
        };
    }
};

pub const Host = struct {
    allocator: Allocator,
    io: std.Io,
    spec: spec.DialogSpec,
    app: ?*aerogel.App = null,
    /// Required to fetch the page and for every request the page makes.
    token: [32]u8,

    /// The first one, which ends the dialog.
    outcome: ?Outcome = null,
    /// When `--timeout` is over, on the loop's clock.
    expires_at: ?i64 = null,

    progress: Progress = .{},
    progress_text: std.ArrayList(u8) = .empty,
    /// The strings of the step with the same index.
    step_arenas: std.ArrayList(std.heap.ArenaAllocator) = .empty,
    steps: std.ArrayList(spec.Step) = .empty,
    /// The text of the `| ` lines. The page has been sent the first `output_sent`.
    output: std.ArrayList([]const u8) = .empty,
    output_sent: usize = 0,
    /// Where `--progress` input comes from, until its end.
    input: ?std.posix.fd_t = null,
    /// The part of an input line read so far.
    line: std.ArrayList(u8) = .empty,
    line_too_long: bool = false,

    /// A longer line of input is skipped.
    const max_line = 4095;

    const Progress = struct {
        percent: f64 = 0,
        /// From a `# text` line; until then the page shows `--text`.
        text: ?[]const u8 = null,
        /// Stdin ended and the dialog waits for OK.
        done: bool = false,
        steps: []const spec.Step = &.{},
    };

    pub fn init(allocator: std.mem.Allocator, io: std.Io, dialog_spec: spec.DialogSpec) Host {
        var random: [16]u8 = undefined;
        io.random(&random);
        return .{
            .allocator = allocator,
            .io = io,
            .spec = dialog_spec,
            .token = std.fmt.bytesToHex(random, .lower),
            .progress = .{ .percent = @floatFromInt(dialog_spec.percentage) },
        };
    }

    /// Only the first outcome counts.
    fn finish(self: *Host, outcome: Outcome) void {
        if (self.outcome != null) return;
        self.outcome = outcome;
        const app = self.app orelse return;
        // Not at once: the page's request is still to be answered.
        app.tasks().?.post(self, exit) catch self.exit();
    }

    /// Writes the answer and ends the process. Taking the app down first would make whoever
    /// asked wait for longer.
    fn exit(self: *Host) void {
        const outcome = self.outcome.?;
        if (outcome == .ok) if (outcome.ok) |line| {
            std.Io.File.stdout().writeStreamingAll(self.io, line) catch {};
            if (self.spec.hasSensitiveOutput()) std.crypto.secureZero(u8, line);
        };
        std.process.exit(@backingInt(outcome.exitCode()));
    }

    /// For the loop, as is what follows: waits for input and for the timeout.
    pub fn pollfds(self: *const Host) [1]aerogel.PollFd {
        const fd = if (self.outcome == null) self.input orelse -1 else -1;
        return .{.{ .fd = fd, .events = std.posix.POLL.IN, .revents = 0 }};
    }

    pub fn deadline(self: *const Host) ?i64 {
        return if (self.outcome == null) self.expires_at else null;
    }

    pub fn step(self: *Host, fds: []const aerogel.PollFd, now: i64) void {
        if (fds[0].revents != 0) self.readInput();
        if (now >= self.expires_at orelse return) self.finish(.timeout);
    }

    /// Reads once, which doesn't wait after poll(). A regular file is always ready.
    pub fn readInput(self: *Host) void {
        var buf: [4096]u8 = undefined;
        const n = std.posix.read(self.input.?, &buf) catch |err| switch (err) {
            error.WouldBlock => return,
            else => 0,
        };
        if (n > 0) return self.progressInput(buf[0..n]);
        self.input = null;
        self.progressEnd();
    }

    fn pushProgress(self: *Host) void {
        const bridge = (self.app orelse return).bridge orelse return;
        bridge.outbox.sendEvent("progress", self.progress);
    }

    /// Only the new lines, and where they go: the whole output can be long.
    fn pushOutput(self: *Host) void {
        if (self.output_sent == self.output.items.len) return;
        const bridge = (self.app orelse return).bridge orelse return;
        bridge.outbox.sendEvent("output", .{ .from = self.output_sent, .lines = self.output.items[self.output_sent..] });
        self.output_sent = self.output.items.len;
    }

    /// Some `--progress` input, which can end in the middle of a line.
    pub fn progressInput(self: *Host, bytes: []const u8) void {
        defer self.pushOutput();
        var rest = bytes;
        while (std.mem.findScalar(u8, rest, '\n')) |end| {
            self.addToLine(rest[0..end]);
            rest = rest[end + 1 ..];
            self.progressLine();
            // `--auto-close` has ended the dialog.
            if (self.outcome != null) return;
        }
        self.addToLine(rest);
    }

    fn addToLine(self: *Host, part: []const u8) void {
        if (self.line.items.len + part.len > max_line) self.line_too_long = true;
        if (self.line_too_long) return;
        self.line.appendSlice(self.allocator, part) catch {
            self.line_too_long = true;
        };
    }

    /// `line` is complete.
    fn progressLine(self: *Host) void {
        defer {
            self.line.clearRetainingCapacity();
            self.line_too_long = false;
        }
        if (self.line_too_long) return;
        if (std.mem.startsWith(u8, self.line.items, "{")) {
            self.setStep(self.line.items) catch return;
            return self.pushProgress();
        }
        switch (spec.parseProgressLine(self.line.items)) {
            .none => return,
            .output => |text| {
                // Commands can print any bytes, but JSON strings are UTF-8.
                const line = std.fmt.allocPrint(self.allocator, "{f}", .{std.unicode.fmtUtf8(text)}) catch return;
                self.output.append(self.allocator, line) catch self.allocator.free(line);
                return;
            },
            .text => |text| {
                self.progress_text.clearRetainingCapacity();
                self.progress_text.appendSlice(self.allocator, text) catch return;
                self.progress.text = self.progress_text.items;
            },
            .percent => |percent| self.progress.percent = percent,
        }
        self.pushProgress();
        if (self.spec.auto_close and self.progress.percent >= 100) self.finish(.{ .ok = null });
    }

    fn setStep(self: *Host, json: []const u8) !void {
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        errdefer arena.deinit();
        const new = try std.json.parseFromSliceLeaky(spec.Step, arena.allocator(), json, .{ .allocate = .alloc_always });
        for (self.steps.items, self.step_arenas.items) |*old, *old_arena| {
            if (!std.mem.eql(u8, old.step, new.step)) continue;
            old.* = new;
            old_arena.deinit();
            old_arena.* = arena;
            return;
        }
        try self.steps.ensureUnusedCapacity(self.allocator, 1);
        try self.step_arenas.append(self.allocator, arena);
        self.steps.appendAssumeCapacity(new);
        self.progress.steps = self.steps.items;
    }

    /// The `--progress` input has ended.
    pub fn progressEnd(self: *Host) void {
        self.progressLine();
        self.pushOutput();
        if (self.spec.auto_close) return self.finish(.{ .ok = null });
        // With steps, some may have failed or been skipped.
        if (self.steps.items.len == 0) self.progress.percent = 100;
        self.progress.done = true;
        self.pushProgress();
    }

    /// The stdout line for the page's field values: all of them for forms and multiple file
    /// selection, else the first (an empty line if there is none).
    pub fn formatOutput(self: *const Host, values: []const []const u8) !?[]u8 {
        const all = switch (self.spec.mode) {
            .info, .warning, .err, .question, .progress => return null,
            .password, .entry => false,
            .file_selection => self.spec.multiple and !self.spec.save,
            .forms => true,
        };
        return try spec.formatJoined(
            self.allocator,
            if (all) values else values[0..@min(1, values.len)],
            self.spec.separator,
        );
    }

    fn submit(self: *Host, body: []const u8) !void {
        const parsed = try std.json.parseFromSlice(struct { values: []const []const u8 = &.{} }, self.allocator, body, .{});
        defer parsed.deinit();
        // The strings point into the request body or the parse arena; zero secrets in either.
        defer if (self.spec.hasSensitiveOutput()) {
            for (parsed.value.values) |value| std.crypto.secureZero(u8, @constCast(value));
        };
        self.finish(.{ .ok = try self.formatOutput(parsed.value.values) });
    }

    fn middleware(ctx: ?*anyopaque, req: *aerogel.Request, res: *aerogel.Response, next: *const aerogel.Next) anyerror!void {
        const self: *Host = @ptrCast(@alignCast(ctx.?));
        const server = self.app.?.server.?;
        const get = std.mem.eql(u8, req.method, "GET");
        const post = std.mem.eql(u8, req.method, "POST");

        if (build_options.production) {
            for (assets) |asset| {
                if (get and std.mem.eql(u8, req.path, asset.path)) {
                    return server.sendWithSecurityHeaders(res, asset.mime, asset.body, null);
                }
            }

            // The page carries the bridge's secret, so it needs the token too (`?k=`).
            if (get and std.mem.eql(u8, req.path, "/")) {
                if (!std.mem.startsWith(u8, req.query, "k=") or !self.tokenMatches(req.query["k=".len..])) {
                    return res.send(403, "text/plain; charset=utf-8", "forbidden");
                }
                const html = try server.injectShim(page_html);
                defer self.allocator.free(html);
                return server.sendWithSecurityHeaders(res, "text/html; charset=utf-8", html, null);
            }

            // Never call `next`: aerogel's file server would expose the current directory.
            if (!std.mem.startsWith(u8, req.path, "/_md/")) return res.notFound("not found");
        } else {
            // In dev mode `appDirectory` points at dist/, so `staticMiddleware` serves UI files with token check.
            if (!std.mem.startsWith(u8, req.path, "/_md/")) return next.run();
        }
        if (!self.tokenMatches(req.header("X-MD-Token") orelse "")) {
            return res.send(403, "text/plain; charset=utf-8", "invalid token");
        }

        if (get and std.mem.eql(u8, req.path, "/_md/spec")) {
            const body = try std.json.Stringify.valueAlloc(req.arena, .{ .spec = self.spec, .progress = self.progress, .output = self.output.items }, .{});
            return res.send(200, "application/json", body);
        }
        if (post and std.mem.eql(u8, req.path, "/_md/submit")) {
            self.submit(req.body) catch return res.send(400, "text/plain; charset=utf-8", "invalid values");
        } else if (post and std.mem.eql(u8, req.path, "/_md/cancel")) {
            self.finish(.cancel);
        } else return res.notFound("not found");
        return res.send(200, "application/json", "{}");
    }

    fn tokenMatches(self: *const Host, candidate: []const u8) bool {
        if (candidate.len != self.token.len) return false;
        return std.crypto.timing_safe.eql([32]u8, self.token, candidate[0..32].*);
    }
};

/// Show the dialog, write the answer and exit the process with the dialog's exit code.
pub fn run(init: std.process.Init, dialog_spec: spec.DialogSpec) !noreturn {
    const io = init.io;
    const arena = init.arena.allocator();

    var shown = dialog_spec;
    shown.title = shown.title orelse shown.mode.defaultTitle();
    // The page's fs_* calls take absolute paths only.
    if (shown.filename) |name| {
        shown.filename = try std.fs.path.resolve(arena, &.{ try std.process.currentPathAlloc(io, arena), name });
    }

    const size = shown.windowSize();
    shown.width = size.width;
    shown.height = size.height;

    var host = Host.init(init.gpa, io, shown);

    const dev_url_mode = init.environ_map.get("AEROGEL_DEV_URL") != null;
    const ui_dir: []const u8 = if (build_options.production or dev_url_mode)
        "."
    else
        std.Io.Dir.cwd().realPathFileAlloc(io, build_options.dev_ui_dir orelse return error.MissingDevUiDir, arena) catch |err| {
            std.debug.print("md-dialog: can't open {s}: {t}\n", .{ build_options.dev_ui_dir.?, err });
            return err;
        };

    const file_chooser = shown.mode == .file_selection;
    const app = try aerogel.App.init(init, .{
        .config = .{
            .appId = "md-dialog",
            .appName = "md-dialog",
            .fileServer = true,
            .port = aerogel.utils.freePort(io),
            .appDirectory = ui_dir,
            .builtinFs = if (file_chooser) .{ .roots = &fs_roots } else null,
            .permissions = .{
                .strictOrigin = true,
                .functions = if (file_chooser) &fs_functions else &.{},
                .csp = "default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; font-src 'self' data:; connect-src 'self' ws://localhost:*;",
                // The file chooser browses the user's own files.
                .sandbox = .{ .enabled = false },
            },
        },
        .watch_ui = !build_options.production,
        .allow_embedded_package = false,
        .default_installer = false,
    });
    host.app = app;
    // Ahead of the file server.
    try app.server.?.useFirst(&host, Host.middleware);

    const loop = app.tasks().?;
    if (shown.mode == .progress) host.input = std.posix.STDIN_FILENO;
    if (shown.timeout) |seconds| {
        if (seconds > 0) host.expires_at = loop.now() + @as(i64, seconds) * 1000;
    }
    try loop.add(.init(&host));

    // An answer exits from the loop. This returns if the window closes, or on SIGINT or SIGTERM.
    _ = try app.runDesktopWindow(init, .{
        .token = &host.token,
        .fixed_size = .{ .width = @intCast(size.width), .height = @intCast(size.height) },
        .allow_fallback = true,
    });
    std.process.exit(@backingInt(spec.ExitCode.cancel));
}
