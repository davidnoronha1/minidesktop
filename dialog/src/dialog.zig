//! One dialog, from opening its window to exiting.
//!
//! md-dialog serves the page itself from an in-process aerogel app, and the shared aerogel daemon
//! opens a window on it (`aerogel.client.openWindow`). Whatever ends the dialog first (a button,
//! the window closing, the timeout, the end of the progress) puts an `Outcome` on a queue, and the
//! process writes the answer and exits. That also closes the window: the daemon closes it when
//! the launcher's connection drops.

const std = @import("std");
const Allocator = std.mem.Allocator;
const aerogel = @import("aerogel");
const spec = @import("spec.zig");

const page_html = @embedFile("ui/dialog.html");

const js_mime = "text/javascript; charset=utf-8";
const css_mime = "text/css; charset=utf-8";
const Asset = struct { path: []const u8, mime: []const u8, body: []const u8 };

/// The page's scripts and styles. The "ui_*" names are the monorepo's shared components (ui/),
/// added as imports in build.zig.
const assets = [_]Asset{
    .{ .path = "/dialog.js", .mime = js_mime, .body = @embedFile("ui/dialog.js") },
    .{ .path = "/dialog.css", .mime = css_mime, .body = @embedFile("ui/dialog.css") },
    .{ .path = "/ui/index.js", .mime = js_mime, .body = @embedFile("ui_index") },
    .{ .path = "/ui/ui.css", .mime = css_mime, .body = @embedFile("ui_css") },
    .{ .path = "/ui/vendor/preact.mjs", .mime = js_mime, .body = @embedFile("ui_preact") },
    .{ .path = "/ui/vendor/hooks.mjs", .mime = js_mime, .body = @embedFile("ui_hooks") },
    .{ .path = "/ui/vendor/htm.mjs", .mime = js_mime, .body = @embedFile("ui_htm") },
};

/// The file chooser browses the whole filesystem through aerogel's built-in fs functions.
/// It never reads or writes a file.
const fs_functions = [_][]const u8{ "fs_roots", "fs_stat", "fs_list", "fs_mkdir" };
const fs_roots = [_]aerogel.builtin_fs.Root{.{ .path = "/", .access = .read_write }};

const Outcome = union(enum) {
    /// The line for stdout, if this mode prints one.
    ok: ?[]u8,
    cancel,
    timeout,
    err: anyerror,

    fn exitCode(self: Outcome) spec.ExitCode {
        return switch (self) {
            .ok => .ok,
            .cancel => .cancel,
            .timeout => .timeout,
            .err => .err,
        };
    }
};

const Host = struct {
    allocator: Allocator,
    io: std.Io,
    spec: spec.DialogSpec,
    /// `/md-dialog-<width>x<height>`. The window's app_id comes from it
    /// (chrome-localhost__md-dialog-400x205-Default), and md-layer-proxy reads the size there.
    page_path: []const u8 = "",
    app: ?*aerogel.App = null,
    /// Required to fetch the page and for every request the page makes.
    token: [32]u8,

    outcomes: std.Io.Queue(Outcome),
    outcome_buf: [4]Outcome = undefined,

    /// Guards `progress` and `progress_text`: stdin is read on one thread, requests on another.
    mutex: std.Io.Mutex = .init,
    progress: Progress = .{},
    progress_text: std.ArrayList(u8) = .empty,

    const Progress = struct {
        percent: f64 = 0,
        /// From a `# text` line; until then the page shows `--text`.
        text: ?[]const u8 = null,
        /// Stdin ended and the dialog waits for OK.
        done: bool = false,
    };

    fn init(allocator: std.mem.Allocator, io: std.Io, dialog_spec: spec.DialogSpec) Host {
        var random: [16]u8 = undefined;
        io.random(&random);
        return .{
            .allocator = allocator,
            .io = io,
            .spec = dialog_spec,
            .token = std.fmt.bytesToHex(random, .lower),
            .outcomes = undefined,
            .progress = .{ .percent = @floatFromInt(dialog_spec.percentage) },
        };
    }

    /// Only the first outcome counts; this never blocks.
    fn finish(self: *Host, outcome: Outcome) void {
        _ = self.outcomes.putUncancelable(self.io, &.{outcome}, 0) catch {};
    }

    /// Caller holds `mutex`.
    fn pushProgress(self: *Host) void {
        const bridge = (self.app orelse return).bridge orelse return;
        const json = std.json.Stringify.valueAlloc(self.allocator, self.progress, .{}) catch return;
        defer self.allocator.free(json);
        bridge.enqueueMessage("md-dialog", json);
    }

    /// One line of `--progress` input. True once `--auto-close` has ended the dialog.
    fn progressLine(self: *Host, line: []const u8) bool {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        switch (spec.parseProgressLine(line)) {
            .none => return false,
            .text => |text| {
                self.progress_text.clearRetainingCapacity();
                self.progress_text.appendSlice(self.allocator, text) catch return false;
                self.progress.text = self.progress_text.items;
            },
            .percent => |percent| self.progress.percent = percent,
        }
        self.pushProgress();
        if (!self.spec.auto_close or self.progress.percent < 100) return false;
        self.finish(.{ .ok = null });
        return true;
    }

    /// Reads `--progress` input to its end.
    fn readProgress(self: *Host, reader: *std.Io.Reader) void {
        while (true) {
            const line = reader.takeDelimiter('\n') catch |err| switch (err) {
                // A line longer than the buffer is skipped.
                error.StreamTooLong => {
                    _ = reader.discardDelimiterInclusive('\n') catch break;
                    continue;
                },
                error.ReadFailed => break,
            } orelse break;
            if (self.progressLine(line)) return;
        }
        if (self.spec.auto_close) return self.finish(.{ .ok = null });
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.progress.percent = 100;
        self.progress.done = true;
        self.pushProgress();
    }

    /// The stdout line for the page's field values: all of them for forms and multiple file
    /// selection, else the first (an empty line if there is none).
    fn formatOutput(self: *const Host, values: []const []const u8) !?[]u8 {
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

    fn middleware(ctx: ?*anyopaque, req: *aerogel.Request, res: *aerogel.Response, _: *const aerogel.Next) anyerror!void {
        const self: *Host = @ptrCast(@alignCast(ctx.?));
        const server = self.app.?.server.?;
        const get = std.mem.eql(u8, req.method, "GET");
        const post = std.mem.eql(u8, req.method, "POST");

        for (assets) |asset| {
            if (get and std.mem.eql(u8, req.path, asset.path)) {
                return server.sendWithSecurityHeaders(res, asset.mime, asset.body, null);
            }
        }

        // The page carries the bridge's secret, so it needs the token too (`?k=`).
        if (get and std.mem.eql(u8, req.path, self.page_path)) {
            if (!std.mem.startsWith(u8, req.query, "k=") or !self.tokenMatches(req.query["k=".len..])) {
                return res.send(403, "text/plain; charset=utf-8", "forbidden");
            }
            const html = try server.injectShim(page_html);
            defer self.allocator.free(html);
            return server.sendWithSecurityHeaders(res, "text/html; charset=utf-8", html, null);
        }

        // Never call `next`: aerogel's file server would expose the current directory.
        if (!std.mem.startsWith(u8, req.path, "/_md/")) return res.notFound("not found");
        if (!self.tokenMatches(req.header("X-MD-Token") orelse "")) {
            return res.send(403, "text/plain; charset=utf-8", "invalid token");
        }

        if (get and std.mem.eql(u8, req.path, "/_md/spec")) {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            const body = try std.json.Stringify.valueAlloc(req.arena, .{ .spec = self.spec, .progress = self.progress }, .{});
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

/// Serves the page. Returns only if aerogel was told to stop (SIGINT, SIGTERM).
fn serve(host: *Host) void {
    host.app.?.wait();
    host.finish(.cancel);
}

/// Has the daemon open the window, and waits for it to close.
fn showWindow(host: *Host, init: std.process.Init, url: []const u8) void {
    _ = aerogel.client.openWindow(init, .{ .url = url }) catch |err| return host.finish(.{ .err = err });
    host.finish(.cancel);
}

fn readStdin(host: *Host) void {
    var buf: [4096]u8 = undefined;
    var stdin = std.Io.File.stdin().readerStreaming(host.io, &buf);
    host.readProgress(&stdin.interface);
}

fn expire(host: *Host, seconds: u32) void {
    std.Io.sleep(host.io, .fromSeconds(seconds), .awake) catch return;
    host.finish(.timeout);
}

fn start(comptime function: anytype, args: anytype) !void {
    (try std.Thread.spawn(.{}, function, args)).detach();
}

/// Show the dialog, write the answer and exit the process with the dialog's exit code. The
/// threads and the window go with the process, so nothing is torn down.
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
    host.page_path = try std.fmt.allocPrint(arena, "/md-dialog-{d}x{d}", .{ size.width, size.height });
    host.outcomes = .init(&host.outcome_buf);

    const file_chooser = shown.mode == .file_selection;
    const app = try aerogel.App.init(init, .{
        .config = .{
            .appId = "md-dialog",
            .appName = "md-dialog",
            .fileServer = true,
            .port = aerogel.utils.freePort(io),
            .appDirectory = ".",
            .builtinFs = if (file_chooser) .{ .roots = &fs_roots } else null,
            // The daemon opens the window; this app only serves it.
            .launchBrowser = false,
            .permissions = .{
                .strictOrigin = true,
                .functions = if (file_chooser) &fs_functions else &.{},
                .csp = "default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; connect-src 'self' ws://localhost:*;",
                // The file chooser browses the user's own files.
                .sandbox = .{ .enabled = false },
            },
        },
        .allow_embedded_package = false,
        .default_installer = false,
    });
    host.app = app;
    // Ahead of the file server.
    try app.server.?.useFirst(&host, Host.middleware);
    try app.start();

    const url = try std.fmt.allocPrint(arena, "{s}{s}?k={s}", .{ app.origin.?, host.page_path, &host.token });
    try start(serve, .{&host});
    try start(showWindow, .{ &host, init, url });
    if (shown.mode == .progress) try start(readStdin, .{&host});
    if (shown.timeout) |seconds| {
        if (seconds > 0) try start(expire, .{ &host, seconds });
    }

    const outcome = try host.outcomes.getOne(io);
    switch (outcome) {
        .ok => |output| if (output) |line| {
            std.Io.File.stdout().writeStreamingAll(io, line) catch {};
            if (shown.hasSensitiveOutput()) std.crypto.secureZero(u8, line);
        },
        .err => |err| return err,
        .cancel, .timeout => {},
    }
    std.process.exit(@backingInt(outcome.exitCode()));
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

fn testHost(dialog_spec: spec.DialogSpec) Host {
    return Host.init(std.testing.allocator, std.testing.io, dialog_spec);
}

/// The queued outcome, without blocking.
fn taken(host: *Host) !?Outcome {
    var one: [1]Outcome = undefined;
    return if (try host.outcomes.get(host.io, &one, 0) == 1) one[0] else null;
}

test "progress: --auto-close ends at 100, ignoring the rest" {
    var host = testHost(.{ .mode = .progress, .auto_close = true });
    host.outcomes = .init(&host.outcome_buf);
    defer host.progress_text.deinit(host.allocator);

    var reader = std.Io.Reader.fixed("# Hello\n25\n100\n# Ignored\n");
    host.readProgress(&reader);
    try std.testing.expectEqualStrings("Hello", host.progress.text.?);
    try std.testing.expectEqual(100, host.progress.percent);
    try std.testing.expect((try taken(&host)).? == .ok);
    try std.testing.expect(try taken(&host) == null);
}

test "progress: end of input waits for OK" {
    var host = testHost(.{ .mode = .progress });
    host.outcomes = .init(&host.outcome_buf);
    defer host.progress_text.deinit(host.allocator);

    var reader = std.Io.Reader.fixed("# Working\n40"); // no trailing newline
    host.readProgress(&reader);
    try std.testing.expectEqualStrings("Working", host.progress.text.?);
    try std.testing.expect(host.progress.done);
    try std.testing.expect(try taken(&host) == null);
}

test "output: which values are printed" {
    const values = [_][]const u8{ "alice", "s3cr3t" };
    const forms = testHost(.{ .mode = .forms, .separator = "::" });
    const all = (try forms.formatOutput(&values)).?;
    defer std.testing.allocator.free(all);
    try std.testing.expectEqualStrings("alice::s3cr3t\n", all);

    const entry = testHost(.{ .mode = .entry });
    const first = (try entry.formatOutput(&values)).?;
    defer std.testing.allocator.free(first);
    try std.testing.expectEqualStrings("alice\n", first);

    const info = testHost(.{ .mode = .info });
    try std.testing.expect(try info.formatOutput(&values) == null);
}
