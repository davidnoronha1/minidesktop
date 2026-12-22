const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const aerogel = @import("aerogel");
const spec = @import("spec.zig");
const frontend = @import("frontend.zig");
const fs_rpc = @import("fs_rpc.zig");

const dialog_html_template = @embedFile("ui/dialog.html");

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

/// Build the `Frontend` interface backed by Chromium via the aerogel library.
pub fn asFrontend() frontend.Frontend {
    return .{
        .name = "web",
        .ctx = null,
        .openFn = open,
    };
}

const WebSession = struct {
    allocator: Allocator,
    io: std.Io,
    environ_map: *const std.process.Environ.Map,
    spec_ref: *const spec.DialogSpec,
    app: *aerogel.App,
    rpc_token: [32]u8,
    cached_html: ?[]u8 = null,

    mutex: std.Io.Mutex = std.Io.Mutex.init,
    cond: std.Io.Condition = std.Io.Condition.init,
    finished: bool = false,
    result_kind: frontend.RawResult.Kind = .cancel,
    result_values: [][]u8 = &.{},
    result_values_allocated: bool = false,
    error_message: ?[]const u8 = null,

    start_ns: i96 = 0,
    trace_startup: bool = false,
    visible_logged: bool = false,
    closed: bool = false,

    fn shouldTraceStartup(environ_map: *const std.process.Environ.Map) bool {
        const val = environ_map.get("MD_DIALOG_TRACE_STARTUP") orelse return false;
        return val.len > 0 and !std.mem.eql(u8, val, "0");
    }

    fn traceMs(self: *const WebSession, label: []const u8) void {
        const elapsed_us: i64 = @intCast(@divTrunc(std.Io.Clock.awake.now(self.io).nanoseconds - self.start_ns, std.time.ns_per_us));
        var buf: [128]u8 = undefined;
        const whole = @divTrunc(elapsed_us, 1000);
        const frac = @mod(@abs(elapsed_us), 1000);
        const msg = std.fmt.bufPrint(&buf, "md-dialog trace (web): {s}={d}.{d:0>3}ms\n", .{ label, whole, frac }) catch return;
        _ = std.c.write(2, msg.ptr, msg.len);
    }

    fn originAllowed(self: *const WebSession, origin_val: ?[]const u8) bool {
        const expected = self.app.origin orelse return false;
        const orig = origin_val orelse return true; // same-origin GET may omit Origin
        const localhost = "http://localhost:";
        const loopback = "http://127.0.0.1:";
        return std.ascii.eqlIgnoreCase(orig, expected) or
            (std.mem.startsWith(u8, expected, localhost) and std.mem.startsWith(u8, orig, loopback) and
                std.mem.eql(u8, expected[localhost.len..], orig[loopback.len..])) or
            (std.mem.startsWith(u8, expected, loopback) and std.mem.startsWith(u8, orig, localhost) and
                std.mem.eql(u8, expected[loopback.len..], orig[localhost.len..]));
    }

    fn tokenMatches(self: *const WebSession, candidate: []const u8) bool {
        if (candidate.len != self.rpc_token.len) return false;
        return std.crypto.timing_safe.eql([32]u8, self.rpc_token, candidate[0..32].*);
    }

    fn finishWith(self: *WebSession, kind: frontend.RawResult.Kind, values: [][]u8, values_allocated: bool) void {
        self.mutex.lock(self.io) catch return;
        defer self.mutex.unlock(self.io);
        if (self.finished) {
            if (values_allocated) {
                const sensitive = self.spec_ref.hasSensitiveOutput();
                for (values) |v| {
                    if (sensitive) std.crypto.secureZero(u8, v);
                    self.allocator.free(v);
                }
                if (values.len > 0) self.allocator.free(values);
            }
            return;
        }
        self.finished = true;
        self.result_kind = kind;
        self.result_values = values;
        self.result_values_allocated = values_allocated;
        self.cond.signal(self.io);
    }

    fn buildHtml(self: *WebSession) ![]u8 {
        if (self.cached_html) |h| return h;
        const server = self.app.server.?;
        const meta = try std.fmt.allocPrint(
            self.allocator,
            "<meta name=\"md-dialog-token\" content=\"{s}\">",
            .{&self.rpc_token},
        );
        defer self.allocator.free(meta);

        const needle = "<head>";
        const with_meta = if (std.mem.indexOf(u8, dialog_html_template, needle)) |idx| blk: {
            const pos = idx + needle.len;
            break :blk try std.fmt.allocPrint(
                self.allocator,
                "{s}{s}{s}",
                .{ dialog_html_template[0..pos], meta, dialog_html_template[pos..] },
            );
        } else try std.fmt.allocPrint(self.allocator, "{s}{s}", .{ meta, dialog_html_template });
        defer self.allocator.free(with_meta);

        const injected = try server.injectShim(with_meta);
        self.cached_html = injected;
        return injected;
    }

    fn buildSpecJson(self: *const WebSession, allocator: Allocator) ![]u8 {
        const sp = self.spec_ref;
        var out: std.Io.Writer.Allocating = .init(allocator);
        errdefer out.deinit();
        var s: std.json.Stringify = .{ .writer = &out.writer };

        try s.beginObject();
        try s.objectField("mode");
        try s.write(switch (sp.mode) {
            .password => "password",
            .entry => "entry",
            .question => "question",
            .info => "info",
            .warning => "warning",
            .err => "error",
            .progress => "progress",
            .file_selection => "file_selection",
            .forms => "forms",
        });
        try s.objectField("title");
        try s.write(sp.title orelse sp.mode.defaultTitle());
        try s.objectField("text");
        if (sp.text) |t| try s.write(t) else try s.write(null);
        try s.objectField("width");
        try s.write(sp.width orelse 0);
        try s.objectField("height");
        try s.write(sp.height orelse 0);
        try s.objectField("entry_text");
        if (sp.entry_text) |t| try s.write(t) else try s.write(null);
        try s.objectField("hide_text");
        try s.write(sp.hide_text);
        try s.objectField("ok_label");
        if (sp.ok_label) |t| try s.write(t) else try s.write(null);
        try s.objectField("cancel_label");
        if (sp.cancel_label) |t| try s.write(t) else try s.write(null);
        try s.objectField("percentage");
        try s.write(sp.percentage);
        try s.objectField("pulsate");
        try s.write(sp.pulsate);
        try s.objectField("auto_close");
        try s.write(sp.auto_close);
        try s.objectField("no_cancel");
        try s.write(sp.no_cancel);
        try s.objectField("directory");
        try s.write(sp.directory);
        try s.objectField("save");
        try s.write(sp.save);
        try s.objectField("multiple");
        try s.write(sp.multiple);
        try s.objectField("filename");
        if (sp.filename) |t| try s.write(t) else try s.write(null);
        try s.objectField("confirm_overwrite");
        try s.write(sp.confirm_overwrite);
        try s.objectField("trace_startup");
        try s.write(self.trace_startup);
        try s.objectField("form_fields");
        try s.beginArray();
        for (sp.form_fields) |field| {
            try s.beginObject();
            try s.objectField("kind");
            try s.write(switch (field.kind) {
                .entry => "entry",
                .password => "password",
                .combo => "combo",
            });
            try s.objectField("label");
            try s.write(field.label);
            try s.objectField("combo_values");
            try s.beginArray();
            for (field.combo_values) |v| try s.write(v);
            try s.endArray();
            try s.endObject();
        }
        try s.endArray();
        try s.endObject();
        return out.toOwnedSlice();
    }

    fn handleSubmit(self: *WebSession, body: []const u8) !void {
        const SubmitReq = struct {
            values: [][]u8 = &.{},
        };
        var parsed = std.json.parseFromSlice(SubmitReq, self.allocator, body, .{
            .ignore_unknown_fields = true,
            .allocate = .alloc_always,
        }) catch return error.InvalidJson;
        defer {
            // Clear sensitive strings parsed from JSON before freeing.
            if (self.spec_ref.hasSensitiveOutput()) {
                for (parsed.value.values) |v| {
                    std.crypto.secureZero(u8, v);
                }
            }
            parsed.deinit();
        }

        var vals = try self.allocator.alloc([]u8, parsed.value.values.len);
        var filled: usize = 0;
        errdefer {
            for (vals[0..filled]) |v| {
                if (self.spec_ref.hasSensitiveOutput()) std.crypto.secureZero(u8, v);
                self.allocator.free(v);
            }
            self.allocator.free(vals);
        }
        for (parsed.value.values, 0..) |v, i| {
            vals[i] = try self.allocator.dupe(u8, v);
            filled += 1;
        }
        self.finishWith(.ok, vals, true);
    }

    fn middleware(ctx: ?*anyopaque, req: *aerogel.Request, res: *aerogel.Response, next: *const aerogel.Next) anyerror!void {
        const self: *WebSession = @ptrCast(@alignCast(ctx.?));

        const is_index = std.mem.eql(u8, req.path, "/") or std.mem.eql(u8, req.path, "/index.html");
        if (is_index and (std.mem.eql(u8, req.method, "GET") or std.mem.eql(u8, req.method, "HEAD"))) {
            const html = try self.buildHtml();
            try self.app.server.?.sendWithSecurityHeaders(res, "text/html; charset=utf-8", html, null);
            return;
        }

        if (std.mem.eql(u8, req.method, "GET")) {
            for (assets) |asset| {
                if (std.mem.eql(u8, req.path, asset.path)) {
                    try self.app.server.?.sendWithSecurityHeaders(res, asset.mime, asset.body, null);
                    return;
                }
            }
        }

        if (!std.mem.startsWith(u8, req.path, "/_md/")) {
            return next.run();
        }

        if (!self.originAllowed(req.header("Origin"))) {
            try res.send(403, "text/plain; charset=utf-8", "forbidden");
            return;
        }

        // Verify per-process RPC token (header for fetch, or body token for sendBeacon on cancel).
        var authed = false;
        if (req.header("X-MD-Token")) |tok| {
            authed = self.tokenMatches(tok);
        } else if (std.mem.eql(u8, req.path, "/_md/cancel") and req.body.len > 0) {
            const BeaconReq = struct { token: []const u8 = "" };
            var tmp_arena = std.heap.ArenaAllocator.init(self.allocator);
            defer tmp_arena.deinit();
            if (std.json.parseFromSliceLeaky(BeaconReq, tmp_arena.allocator(), req.body, .{
                .ignore_unknown_fields = true,
            })) |b| {
                authed = self.tokenMatches(b.token);
            } else |_| {}
        }

        if (!authed) {
            try res.send(403, "text/plain; charset=utf-8", "invalid token");
            return;
        }

        if (std.mem.eql(u8, req.path, "/_md/spec") and std.mem.eql(u8, req.method, "GET")) {
            const body = try self.buildSpecJson(req.arena);
            try res.send(200, "application/json", body);
            return;
        }
        if (std.mem.eql(u8, req.path, "/_md/submit") and std.mem.eql(u8, req.method, "POST")) {
            self.handleSubmit(req.body) catch {
                try res.send(400, "text/plain; charset=utf-8", "invalid submit payload");
                return;
            };
            try res.send(200, "application/json", "{\"ok\":true}");
            return;
        }
        if (std.mem.eql(u8, req.path, "/_md/cancel") and std.mem.eql(u8, req.method, "POST")) {
            self.finishWith(.cancel, &.{}, false);
            try res.send(200, "application/json", "{\"ok\":true}");
            return;
        }
        if (std.mem.eql(u8, req.path, "/_md/fs/list_dir") and std.mem.eql(u8, req.method, "POST")) {
            const body = try fs_rpc.listDirJson(req.arena, self.io, req.body);
            try res.send(200, "application/json", body);
            return;
        }
        if (std.mem.eql(u8, req.path, "/_md/fs/stat") and std.mem.eql(u8, req.method, "POST")) {
            const body = try fs_rpc.statJson(req.arena, self.io, req.body);
            try res.send(200, "application/json", body);
            return;
        }
        if (std.mem.eql(u8, req.path, "/_md/fs/home_dir") and std.mem.eql(u8, req.method, "POST")) {
            const body = try fs_rpc.homeDirJson(req.arena, self.environ_map);
            try res.send(200, "application/json", body);
            return;
        }
        if (std.mem.eql(u8, req.path, "/_md/fs/mkdir") and std.mem.eql(u8, req.method, "POST")) {
            const body = try fs_rpc.mkdirJson(req.arena, self.io, req.body);
            try res.send(200, "application/json", body);
            return;
        }
        if (std.mem.eql(u8, req.path, "/_md/trace") and std.mem.eql(u8, req.method, "POST")) {
            if (self.trace_startup and !self.visible_logged) {
                self.visible_logged = true;
                self.traceMs("window_visible");
            }
            try res.send(200, "application/json", "{\"ok\":true}");
            return;
        }

        try res.notFound("not found");
    }

    fn browserExited(self: *WebSession) bool {
        if (builtin.os.tag == .windows) return false;
        const pid = self.app.browser_pid;
        if (pid <= 0) return false;
        var status: c_int = 0;
        const WNOHANG: c_int = 1;
        const rc = std.c.waitpid(pid, &status, WNOHANG);
        if (rc == pid or rc < 0) {
            self.app.browser_pid = 0;
            return true;
        }
        return false;
    }

    fn terminateBrowser(self: *WebSession) void {
        if (builtin.os.tag == .windows) return;
        const pid = self.app.browser_pid;
        if (pid <= 0) return;

        // First check if already exited.
        var status: c_int = 0;
        const WNOHANG: c_int = 1;
        if (std.c.waitpid(pid, &status, WNOHANG) == pid) {
            self.app.browser_pid = 0;
            return;
        }

        _ = std.c.kill(pid, @enumFromInt(15)); // SIGTERM
        var tries: usize = 0;
        while (tries < 15) : (tries += 1) {
            std.Io.sleep(self.io, .{ .nanoseconds = 20 * std.time.ns_per_ms }, .awake) catch break;
            const rc = std.c.waitpid(pid, &status, WNOHANG);
            if (rc == pid or rc < 0) {
                self.app.browser_pid = 0;
                return;
            }
        }
        _ = std.c.kill(pid, @enumFromInt(9)); // SIGKILL
        _ = std.c.waitpid(pid, &status, 0);
        self.app.browser_pid = 0;
    }
};

fn serializeEvent(allocator: Allocator, event: frontend.Event) !?[]u8 {
    return switch (event) {
        .progress_percent => |pct| try std.json.Stringify.valueAlloc(allocator, .{ .type = "percent", .value = pct }, .{}),
        .progress_text => |txt| try std.json.Stringify.valueAlloc(allocator, .{ .type = "text", .value = txt }, .{}),
        .progress_eof => |e| try std.json.Stringify.valueAlloc(allocator, .{ .type = "eof", .auto_close = e.auto_close }, .{}),
        .finish => try allocator.dupe(u8, "{\"type\":\"finish\"}"),
        .timeout => try allocator.dupe(u8, "{\"type\":\"timeout\"}"),
        .close => try allocator.dupe(u8, "{\"type\":\"close\"}"),
    };
}

fn postFn(ctx: *anyopaque, event: frontend.Event) void {
    const self: *WebSession = @ptrCast(@alignCast(ctx));
    if (self.closed) return;

    if (serializeEvent(self.allocator, event) catch null) |json| {
        defer self.allocator.free(json);
        if (self.app.bridge) |br| {
            br.enqueueMessage("md-dialog", json);
        }
    }

    switch (event) {
        .finish => self.finishWith(.ok, &.{}, false),
        .timeout => self.finishWith(.timed_out, &.{}, false),
        .close => self.finishWith(.cancel, &.{}, false),
        else => {},
    }
}

fn waitFn(ctx: *anyopaque) frontend.RawResult {
    const self: *WebSession = @ptrCast(@alignCast(ctx));

    self.mutex.lock(self.io) catch return .{ .kind = .err, .error_message = "lock failed" };
    defer self.mutex.unlock(self.io);

    while (!self.finished) {
        self.cond.waitTimeout(self.io, &self.mutex, .{
            .duration = .{
                .raw = .{ .nanoseconds = 50 * std.time.ns_per_ms },
                .clock = .awake,
            },
        }) catch {};
        if (self.finished) break;
        if (self.browserExited()) {
            self.finished = true;
            self.result_kind = .cancel;
            break;
        }
    }

    if (self.result_kind == .err) {
        return .{ .kind = .err, .error_message = self.error_message orelse "web frontend error" };
    }
    return .{
        .kind = self.result_kind,
        .values = self.result_values,
        .values_allocated = self.result_values_allocated,
    };
}

fn closeFn(ctx: *anyopaque) void {
    const self: *WebSession = @ptrCast(@alignCast(ctx));
    self.closed = true;
    self.terminateBrowser();
    self.app.deinit();
    if (self.cached_html) |h| self.allocator.free(h);
    self.allocator.destroy(self);
}

const vtable = frontend.Session.VTable{
    .post = postFn,
    .wait = waitFn,
    .close = closeFn,
};

fn generateHexToken(io: std.Io) [32]u8 {
    var raw: [16]u8 = undefined;
    io.random(&raw);
    const hex = "0123456789abcdef";
    var out: [32]u8 = undefined;
    for (raw, 0..) |b, i| {
        out[i * 2] = hex[b >> 4];
        out[i * 2 + 1] = hex[b & 0x0f];
    }
    return out;
}

/// Transport hook: currently launches an in-process `aerogel.App` (cold Chromium).
/// When minidesktop's shared warm aerogel daemon (`daemon-mode`) is ready, swap
/// this function to send a launch request to the daemon socket instead.
fn launchAerogelTransport(
    allocator: Allocator,
    rt: frontend.RuntimeContext,
    port: u16,
) !*aerogel.App {
    var arena_dummy = std.heap.ArenaAllocator.init(allocator);
    defer arena_dummy.deinit();

    const proc_init = std.process.Init{
        .minimal = undefined,
        .arena = &arena_dummy,
        .gpa = allocator,
        .io = rt.io,
        .environ_map = @constCast(rt.environ_map),
        .preopens = undefined,
    };

    return aerogel.App.init(proc_init, .{
        .config = .{
            .appId = "md-dialog",
            .appName = "md-dialog",
            .fileServer = true,
            .port = port,
            .appDirectory = ".",
            .launchBrowser = true,
            .browser = "chrome",
            .permissions = .{
                .strictOrigin = true,
                .csp = "default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; connect-src 'self' ws://localhost:* ws://127.0.0.1:* http://localhost:* http://127.0.0.1:*;",
                .sandbox = .{
                    .enabled = false, // file-selection browses real user paths
                },
            },
        },
        .allow_embedded_package = false,
        .default_installer = false,
    });
}

fn open(
    _: ?*anyopaque,
    allocator: Allocator,
    dialog_spec: *const spec.DialogSpec,
    runtime: ?frontend.RuntimeContext,
) frontend.OpenError!frontend.Session {
    const rt = runtime orelse return error.Unavailable;
    const start_ns = std.Io.Clock.awake.now(rt.io).nanoseconds;
    const trace = WebSession.shouldTraceStartup(rt.environ_map);

    const port = aerogel.utils.freePort(rt.io);
    const app = launchAerogelTransport(allocator, rt, port) catch return error.InitFailed;
    errdefer app.deinit();

    const session = allocator.create(WebSession) catch return error.OutOfMemory;
    errdefer allocator.destroy(session);
    session.* = .{
        .allocator = allocator,
        .io = rt.io,
        .environ_map = rt.environ_map,
        .spec_ref = dialog_spec,
        .app = app,
        .rpc_token = generateHexToken(rt.io),
        .start_ns = start_ns,
        .trace_startup = trace,
    };

    // Insert our route handler right after aerogel's "bridge" middleware (index 0)
    // and before "file_server" so embedded HTML and /_md/* RPC routes win.
    const srv = app.server orelse return error.InitFailed;
    const insert_idx: usize = @min(1, srv.middlewares.items.len);
    srv.middlewares.insert(insert_idx, .{
        .name = "md_dialog",
        .ctx = session,
        .handler = WebSession.middleware,
    }) catch return error.OutOfMemory;

    app.start() catch {
        return error.InitFailed;
    };

    if (trace) session.traceMs("browser_spawned");
    return .{ .ctx = session, .vtable = &vtable };
}
