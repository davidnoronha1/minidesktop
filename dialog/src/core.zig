const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const spec = @import("spec.zig");
const frontend = @import("frontend.zig");

/// Injectable byte source for `--progress` stdin pumping (allows deterministic
/// unit tests without touching OS fd 0).
pub const ProgressSource = struct {
    ctx: ?*anyopaque = null,
    /// Read up to `buf.len` bytes into `buf`.
    readFn: *const fn (ctx: ?*anyopaque, buf: []u8) ReadOutcome,

    pub const ReadOutcome = union(enum) {
        bytes: usize,
        eof,
        again,
    };
};

pub const RunOptions = struct {
    runtime: ?frontend.RuntimeContext = null,
    /// Optional custom timeout override in milliseconds (used by unit tests).
    timeout_ms_override: ?u64 = null,
    /// Optional custom progress source (defaults to OS stdin).
    progress_source: ?ProgressSource = null,
};

const TimerState = struct {
    io: std.Io,
    session: frontend.Session,
    done: *std.atomic.Value(bool),
    deadline_ns: i96,
};

fn timeoutThreadMain(state: *TimerState) void {
    const step_ns: i96 = 20 * std.time.ns_per_ms;
    while (!state.done.load(.acquire)) {
        const now_ns = std.Io.Clock.awake.now(state.io).nanoseconds;
        if (now_ns >= state.deadline_ns) {
            if (!state.done.load(.acquire)) {
                state.session.post(.timeout);
            }
            return;
        }
        const rem = state.deadline_ns - now_ns;
        const sleep_ns: i96 = if (rem < step_ns) rem else step_ns;
        std.Io.sleep(state.io, .{ .nanoseconds = sleep_ns }, .awake) catch return;
    }
}

const ProgressPumpState = struct {
    allocator: Allocator,
    io: std.Io,
    session: frontend.Session,
    done: *std.atomic.Value(bool),
    auto_close: bool,
    source: ?ProgressSource,
};

fn readOsStdin(buf: []u8, done: *std.atomic.Value(bool)) ProgressSource.ReadOutcome {
    if (done.load(.acquire)) return .eof;

    if (builtin.os.tag == .linux or builtin.os.tag == .macos or builtin.os.tag == .freebsd or builtin.os.tag == .netbsd or builtin.os.tag == .openbsd) {
        var fds = [1]std.posix.pollfd{.{
            .fd = 0,
            .events = std.posix.POLL.IN,
            .revents = 0,
        }};
        const rc = std.posix.poll(&fds, 50) catch return .eof;
        if (rc == 0) return .again;
        if ((fds[0].revents & (std.posix.POLL.IN | std.posix.POLL.HUP | std.posix.POLL.ERR | std.posix.POLL.NVAL)) == 0) {
            return .again;
        }
        const n = std.c.read(0, buf.ptr, buf.len);
        if (n > 0) return .{ .bytes = @intCast(n) };
        if (n == 0) return .eof;
        const err = std.c.errno(n);
        if (err == .INTR or err == .AGAIN) return .again;
        return .eof;
    } else {
        // Fallback for non-POSIX platforms: blocking read.
        const n = std.c.read(0, buf.ptr, buf.len);
        if (n > 0) return .{ .bytes = @intCast(n) };
        return .eof;
    }
}

fn dispatchProgressLine(ps: *ProgressPumpState, raw_line: []const u8) bool {
    switch (spec.parseProgressLine(raw_line)) {
        .none => return false,
        .text => |text| {
            ps.session.post(.{ .progress_text = text });
            return false;
        },
        .percent => |pct| {
            ps.session.post(.{ .progress_percent = pct });
            if (pct >= 100.0 and ps.auto_close) {
                ps.session.post(.finish);
                return true;
            }
            return false;
        },
    }
}

fn progressThreadMain(ps: *ProgressPumpState) void {
    var line_buf: std.ArrayList(u8) = .empty;
    defer line_buf.deinit(ps.allocator);

    var chunk: [1024]u8 = undefined;
    while (!ps.done.load(.acquire)) {
        const outcome = if (ps.source) |src|
            src.readFn(src.ctx, &chunk)
        else
            readOsStdin(&chunk, ps.done);

        switch (outcome) {
            .again => {
                if (ps.source != null) {
                    std.Io.sleep(ps.io, .{ .nanoseconds = 5 * std.time.ns_per_ms }, .awake) catch return;
                }
            },
            .eof => {
                if (line_buf.items.len > 0) {
                    if (dispatchProgressLine(ps, line_buf.items)) return;
                    line_buf.clearRetainingCapacity();
                }
                if (!ps.done.load(.acquire)) {
                    ps.session.post(.{ .progress_eof = .{ .auto_close = ps.auto_close } });
                    if (ps.auto_close) {
                        ps.session.post(.finish);
                    }
                }
                return;
            },
            .bytes => |n| {
                for (chunk[0..n]) |b| {
                    if (b == '\n') {
                        if (dispatchProgressLine(ps, line_buf.items)) return;
                        line_buf.clearRetainingCapacity();
                    } else {
                        line_buf.append(ps.allocator, b) catch {};
                    }
                }
            },
        }
    }
}

/// Format a `RawResult` into a `spec.Result` according to `dialog_spec`,
/// applying separators/newlines and marking sensitive payloads for zeroing.
pub fn formatResult(
    allocator: Allocator,
    dialog_spec: *const spec.DialogSpec,
    raw: *frontend.RawResult,
) spec.Result {
    const sensitive = dialog_spec.hasSensitiveOutput();
    defer raw.deinit(allocator, sensitive);

    return switch (raw.kind) {
        .timed_out => .{ .exit_code = .timeout },
        .cancel => .{ .exit_code = .cancel },
        .err => .{
            .exit_code = .err,
            .error_message = raw.error_message,
        },
        .ok => blk: {
            const output: ?[]u8 = switch (dialog_spec.mode) {
                .info, .warning, .err, .question, .progress => null,
                .password, .entry => blk2: {
                    const val = if (raw.values.len > 0) raw.values[0] else "";
                    break :blk2 spec.formatLine(allocator, val) catch
                        return .{ .exit_code = .err, .error_message = "out of memory" };
                },
                .file_selection => blk2: {
                    if (dialog_spec.multiple and !dialog_spec.save) {
                        var slices = allocator.alloc([]const u8, raw.values.len) catch
                            return .{ .exit_code = .err, .error_message = "out of memory" };
                        defer allocator.free(slices);
                        for (raw.values, 0..) |v, i| slices[i] = v;
                        break :blk2 spec.formatJoined(allocator, slices, dialog_spec.separator) catch
                            return .{ .exit_code = .err, .error_message = "out of memory" };
                    }
                    const val = if (raw.values.len > 0) raw.values[0] else "";
                    break :blk2 spec.formatLine(allocator, val) catch
                        return .{ .exit_code = .err, .error_message = "out of memory" };
                },
                .forms => blk2: {
                    var slices = allocator.alloc([]const u8, raw.values.len) catch
                        return .{ .exit_code = .err, .error_message = "out of memory" };
                    defer allocator.free(slices);
                    for (raw.values, 0..) |v, i| slices[i] = v;
                    break :blk2 spec.formatJoined(allocator, slices, dialog_spec.separator) catch
                        return .{ .exit_code = .err, .error_message = "out of memory" };
                },
            };
            break :blk .{
                .exit_code = .ok,
                .output = output,
                .sensitive = sensitive,
                .output_allocated = output != null,
            };
        },
    };
}

/// Run a dialog end-to-end through any `frontend.Frontend`.
/// Owns the timeout clock, the `--progress` stdin pump, cancel semantics,
/// output formatting, exit-code mapping, and zeroing raw sensitive buffers.
pub fn run(
    allocator: Allocator,
    dialog_spec: *const spec.DialogSpec,
    fe: frontend.Frontend,
    options: RunOptions,
) spec.Result {
    const session = fe.open(allocator, dialog_spec, options.runtime) catch |err| {
        const msg: []const u8 = switch (err) {
            error.Unavailable => "selected frontend is unavailable",
            error.InitFailed => "failed to initialize frontend",
            error.OutOfMemory => "out of memory",
        };
        return .{ .exit_code = .err, .error_message = msg };
    };
    defer session.close();

    var done = std.atomic.Value(bool).init(false);

    var timer_state: TimerState = undefined;
    var timer_thread: ?std.Thread = null;
    const timeout_ms: ?u64 = options.timeout_ms_override orelse if (dialog_spec.timeout) |secs|
        (if (secs > 0) @as(u64, secs) * 1000 else null)
    else
        null;

    if (timeout_ms) |ms| {
        if (options.runtime) |rt| {
            const now_ns = std.Io.Clock.awake.now(rt.io).nanoseconds;
            timer_state = .{
                .io = rt.io,
                .session = session,
                .done = &done,
                .deadline_ns = now_ns + @as(i96, @intCast(ms)) * std.time.ns_per_ms,
            };
            timer_thread = std.Thread.spawn(.{}, timeoutThreadMain, .{&timer_state}) catch null;
        }
    }

    var progress_state: ProgressPumpState = undefined;
    var progress_thread: ?std.Thread = null;
    if (dialog_spec.mode == .progress) {
        if (options.runtime) |rt| {
            progress_state = .{
                .allocator = allocator,
                .io = rt.io,
                .session = session,
                .done = &done,
                .auto_close = dialog_spec.auto_close,
                .source = options.progress_source,
            };
            progress_thread = std.Thread.spawn(.{}, progressThreadMain, .{&progress_state}) catch null;
        }
    }

    var raw = session.wait();
    done.store(true, .release);

    if (timer_thread) |t| t.join();
    if (progress_thread) |t| {
        if (options.progress_source != null or builtin.os.tag == .linux or builtin.os.tag == .macos or builtin.os.tag == .freebsd or builtin.os.tag == .netbsd or builtin.os.tag == .openbsd) {
            t.join();
        } else {
            t.detach();
        }
    }

    return formatResult(allocator, dialog_spec, &raw);
}

// ---------------------------------------------------------------------------
// Core unit tests using a fake in-memory Frontend
// ---------------------------------------------------------------------------

const FakeEvent = union(enum) {
    percent: f64,
    text: []u8,
    eof: bool,
    finish,
    timeout,
    close,
};

const FakeSession = struct {
    allocator: Allocator,
    io: std.Io,
    mutex: std.Io.Mutex = std.Io.Mutex.init,
    cond: std.Io.Condition = std.Io.Condition.init,
    events: std.ArrayList(FakeEvent) = .empty,
    ended: bool = false,
    outcome: frontend.RawResult.Kind = .cancel,
    preset_values: []const []const u8 = &.{},
    auto_finish_on_event: bool = true,
    closed: bool = false,

    fn postFn(ctx: *anyopaque, event: frontend.Event) void {
        const self: *FakeSession = @ptrCast(@alignCast(ctx));
        self.mutex.lock(self.io) catch return;
        defer self.mutex.unlock(self.io);
        switch (event) {
            .progress_percent => |p| self.events.append(self.allocator, .{ .percent = p }) catch {},
            .progress_text => |t| {
                const dup = self.allocator.dupe(u8, t) catch return;
                self.events.append(self.allocator, .{ .text = dup }) catch self.allocator.free(dup);
            },
            .progress_eof => |e| {
                self.events.append(self.allocator, .{ .eof = e.auto_close }) catch {};
                if (!e.auto_close and self.auto_finish_on_event) {
                    // Simulate user clicking OK once progress hits EOF.
                    self.outcome = .ok;
                    self.ended = true;
                    self.cond.signal(self.io);
                }
            },
            .finish => {
                self.events.append(self.allocator, .finish) catch {};
                self.outcome = .ok;
                self.ended = true;
                self.cond.signal(self.io);
            },
            .timeout => {
                self.events.append(self.allocator, .timeout) catch {};
                self.outcome = .timed_out;
                self.ended = true;
                self.cond.signal(self.io);
            },
            .close => {
                self.events.append(self.allocator, .close) catch {};
                self.outcome = .cancel;
                self.ended = true;
                self.cond.signal(self.io);
            },
        }
    }

    fn waitFn(ctx: *anyopaque) frontend.RawResult {
        const self: *FakeSession = @ptrCast(@alignCast(ctx));
        self.mutex.lock(self.io) catch return .{ .kind = .err, .error_message = "lock failed" };
        defer self.mutex.unlock(self.io);
        while (!self.ended) {
            self.cond.wait(self.io, &self.mutex) catch break;
        }
        if (self.outcome == .ok and self.preset_values.len > 0) {
            const vals = self.allocator.alloc([]u8, self.preset_values.len) catch
                return .{ .kind = .err, .error_message = "oom" };
            for (self.preset_values, 0..) |src, idx| {
                vals[idx] = self.allocator.dupe(u8, src) catch
                    return .{ .kind = .err, .error_message = "oom" };
            }
            return .{
                .kind = .ok,
                .values = vals,
                .values_allocated = true,
            };
        }
        return .{ .kind = self.outcome };
    }

    fn closeFn(ctx: *anyopaque) void {
        const self: *FakeSession = @ptrCast(@alignCast(ctx));
        self.closed = true;
    }

    const vtable = frontend.Session.VTable{
        .post = postFn,
        .wait = waitFn,
        .close = closeFn,
    };

    fn openFn(
        ctx: ?*anyopaque,
        _: Allocator,
        _: *const spec.DialogSpec,
        _: ?frontend.RuntimeContext,
    ) frontend.OpenError!frontend.Session {
        return .{ .ctx = ctx.?, .vtable = &vtable };
    }

    fn asFrontend(self: *FakeSession) frontend.Frontend {
        return .{
            .name = "fake",
            .ctx = self,
            .openFn = openFn,
        };
    }

    fn deinitEvents(self: *FakeSession) void {
        for (self.events.items) |ev| {
            if (ev == .text) self.allocator.free(ev.text);
        }
        self.events.deinit(self.allocator);
    }
};

const ChunkSource = struct {
    chunks: []const []const u8,
    idx: usize = 0,

    fn readFn(ctx: ?*anyopaque, buf: []u8) ProgressSource.ReadOutcome {
        const self: *ChunkSource = @ptrCast(@alignCast(ctx.?));
        if (self.idx >= self.chunks.len) return .eof;
        const c = self.chunks[self.idx];
        self.idx += 1;
        const n = @min(c.len, buf.len);
        @memcpy(buf[0..n], c[0..n]);
        return .{ .bytes = n };
    }

    fn asSource(self: *ChunkSource) ProgressSource {
        return .{ .ctx = self, .readFn = readFn };
    }
};

test "core: timeout fires and returns exit 5" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;
    var env = std.process.Environ.Map.init(alloc);
    defer env.deinit();

    var fake = FakeSession{ .allocator = alloc, .io = io };
    defer fake.deinitEvents();

    const s = spec.DialogSpec{ .mode = .info, .text = "hi", .timeout = 1 };
    var res = run(alloc, &s, fake.asFrontend(), .{
        .runtime = .{ .io = io, .environ_map = &env },
        .timeout_ms_override = 40,
    });
    defer res.deinit(alloc);

    try std.testing.expectEqual(spec.ExitCode.timeout, res.exit_code);
    try std.testing.expect(fake.closed);
    try std.testing.expectEqual(@as(usize, 1), fake.events.items.len);
    try std.testing.expect(fake.events.items[0] == .timeout);
}

test "core: cancel returns exit 1 with no output" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;
    var env = std.process.Environ.Map.init(alloc);
    defer env.deinit();

    var fake = FakeSession{
        .allocator = alloc,
        .io = io,
        .ended = true,
        .outcome = .cancel,
        .preset_values = &.{"ignored"},
    };
    defer fake.deinitEvents();

    const s = spec.DialogSpec{ .mode = .entry };
    var res = run(alloc, &s, fake.asFrontend(), .{
        .runtime = .{ .io = io, .environ_map = &env },
    });
    defer res.deinit(alloc);

    try std.testing.expectEqual(spec.ExitCode.cancel, res.exit_code);
    try std.testing.expect(res.output == null);
    try std.testing.expect(fake.closed);
}

test "core: formats forms output and marks password sensitive" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;
    var env = std.process.Environ.Map.init(alloc);
    defer env.deinit();

    const fields = [_]spec.FormField{
        .{ .kind = .entry, .label = "User" },
        .{ .kind = .password, .label = "Pass" },
        .{ .kind = .combo, .label = "Fmt", .combo_values = &.{ "zip", "7z" } },
    };

    var fake = FakeSession{
        .allocator = alloc,
        .io = io,
        .ended = true,
        .outcome = .ok,
        .preset_values = &.{ "alice", "s3cr3t", "zip" },
    };
    defer fake.deinitEvents();

    const s = spec.DialogSpec{ .mode = .forms, .form_fields = &fields, .separator = "::" };
    var res = run(alloc, &s, fake.asFrontend(), .{
        .runtime = .{ .io = io, .environ_map = &env },
    });
    defer res.deinit(alloc);

    try std.testing.expectEqual(spec.ExitCode.ok, res.exit_code);
    try std.testing.expect(res.sensitive);
    try std.testing.expectEqualStrings("alice::s3cr3t::zip\n", res.output.?);
}

test "core: progress pump parses split chunks and auto-closes at 100" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;
    var env = std.process.Environ.Map.init(alloc);
    defer env.deinit();

    var chunks = ChunkSource{ .chunks = &.{ "# Hel", "lo\n2", "5\n100\n# Ignored after 100\n" } };
    var fake = FakeSession{ .allocator = alloc, .io = io };
    defer fake.deinitEvents();

    const s = spec.DialogSpec{ .mode = .progress, .auto_close = true };
    var res = run(alloc, &s, fake.asFrontend(), .{
        .runtime = .{ .io = io, .environ_map = &env },
        .progress_source = chunks.asSource(),
    });
    defer res.deinit(alloc);

    try std.testing.expectEqual(spec.ExitCode.ok, res.exit_code);
    try std.testing.expectEqual(@as(usize, 4), fake.events.items.len);
    try std.testing.expectEqualStrings("Hello", fake.events.items[0].text);
    try std.testing.expectEqual(@as(f64, 25.0), fake.events.items[1].percent);
    try std.testing.expectEqual(@as(f64, 100.0), fake.events.items[2].percent);
    try std.testing.expect(fake.events.items[3] == .finish);
}

test "core: progress pump EOF without auto-close waits for OK" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;
    var env = std.process.Environ.Map.init(alloc);
    defer env.deinit();

    var chunks = ChunkSource{ .chunks = &.{ "# Working\n", "40" } }; // no trailing newline
    var fake = FakeSession{ .allocator = alloc, .io = io, .auto_finish_on_event = true };
    defer fake.deinitEvents();

    const s = spec.DialogSpec{ .mode = .progress, .auto_close = false };
    var res = run(alloc, &s, fake.asFrontend(), .{
        .runtime = .{ .io = io, .environ_map = &env },
        .progress_source = chunks.asSource(),
    });
    defer res.deinit(alloc);

    try std.testing.expectEqual(spec.ExitCode.ok, res.exit_code);
    try std.testing.expectEqual(@as(usize, 3), fake.events.items.len);
    try std.testing.expectEqualStrings("Working", fake.events.items[0].text);
    try std.testing.expectEqual(@as(f64, 40.0), fake.events.items[1].percent);
    try std.testing.expect(!fake.events.items[2].eof);
}
