// Runtime dialog helper implementing ONLY the md-dialog / zenity subset:
//   md-dialog (if on PATH) -> zenity (if on PATH) -> plain stderr fallback.

const std = @import("std");
const zutil = @import("zutil.zig");
const sz = @import("sevenzip.zig");

const c = @import("c");

fn findDialogBin(allocator: std.mem.Allocator) ?[:0]u8 {
    const path_env = if (c.getenv("PATH")) |p| std.mem.span(p) else return null;
    for ([_][]const u8{ "md-dialog", "zenity" }) |name| {
        var it = std.mem.tokenizeScalar(u8, path_env, ':');
        while (it.next()) |dir| {
            const full = std.fmt.allocPrintSentinel(allocator, "{s}/{s}", .{ dir, name }, 0) catch continue;
            if (c.access(full.ptr, c.X_OK) == 0) return full;
            allocator.free(full);
        }
    }
    return null;
}

const Argv = [*:null]?[*:0]const u8;

/// Builds a C argv in `arena`, before fork so the child never allocates.
fn cArgv(arena: std.mem.Allocator, argv: []const []const u8) !Argv {
    const out = try arena.allocSentinel(?[*:0]const u8, argv.len, null);
    for (argv, out) |arg, *slot| slot.* = (try arena.dupeSentinel(u8, arg, 0)).ptr;
    return out.ptr;
}

/// Runs `argv`, capturing up to `out_buf.len` bytes of stdout in `out_buf`.
fn spawnCapture(allocator: std.mem.Allocator, argv: []const []const u8, out_buf: []u8) !struct { status: i32, len: usize } {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const c_argv = try cArgv(arena.allocator(), argv);

    var fds: [2]c_int = undefined;
    if (c.pipe(&fds) != 0) return error.PipeFailed;

    const pid = c.fork();
    if (pid < 0) {
        _ = c.close(fds[0]);
        _ = c.close(fds[1]);
        return error.ForkFailed;
    }

    if (pid == 0) {
        _ = c.close(fds[0]);
        _ = c.dup2(fds[1], c.STDOUT_FILENO);
        _ = c.close(fds[1]);
        _ = c.execv(c_argv[0].?, @ptrCast(c_argv));
        c._exit(127);
    }

    _ = c.close(fds[1]);
    var total: usize = 0;
    while (total < out_buf.len) {
        const n = c.read(fds[0], out_buf.ptr + total, out_buf.len - total);
        if (n <= 0) break;
        total += @intCast(n);
    }
    _ = c.close(fds[0]);

    var wstatus: c_int = 0;
    _ = c.waitpid(pid, &wstatus, 0);
    return .{ .status = zutil.exitCode(wstatus), .len = total };
}

pub fn showError(allocator: std.mem.Allocator, title: []const u8, text: []const u8) void {
    if (findDialogBin(allocator)) |bin| {
        defer allocator.free(bin);
        var dummy: [16]u8 = undefined;
        const argv = [_][]const u8{ bin, "--error", "--title", title, "--text", text };
        _ = spawnCapture(allocator, &argv, &dummy) catch {};
        return;
    }
    for ([_][]const u8{ "md-archive error: ", text, "\n" }) |part| _ = zutil.writeAll(c.STDERR_FILENO, part);
}

/// Prompts for a password via md-dialog/zenity `--password --title T`.
/// Writes NUL-terminated password directly into `out_buf` (memory only).
pub fn askPassword(allocator: std.mem.Allocator, title: []const u8, out_buf: []u8) sz.PasswordStatus {
    const bin = findDialogBin(allocator) orelse {
        _ = zutil.writeAll(c.STDERR_FILENO, "md-archive: password required (no md-dialog or zenity found on PATH)\n");
        return .unavailable;
    };
    defer allocator.free(bin);

    const argv = [_][]const u8{ bin, "--password", "--title", title };
    var raw: [1024]u8 = undefined;
    defer std.crypto.secureZero(u8, &raw);

    const res = spawnCapture(allocator, &argv, &raw) catch return .unavailable;
    if (res.status == 1) return .cancelled;
    if (res.status != 0) return .unavailable;

    if (out_buf.len == 0) return .unavailable;
    return sz.providePassword(out_buf, std.mem.trimEnd(u8, raw[0..res.len], "\r\n"));
}

pub fn confirmQuestion(allocator: std.mem.Allocator, title: []const u8, text: []const u8) bool {
    const bin = findDialogBin(allocator) orelse return false;
    defer allocator.free(bin);
    var dummy: [16]u8 = undefined;
    const argv = [_][]const u8{ bin, "--question", "--title", title, "--text", text };
    const res = spawnCapture(allocator, &argv, &dummy) catch return false;
    return res.status == 0;
}

pub fn fileSelect(allocator: std.mem.Allocator, title: []const u8, directory: bool, save: bool, filename: ?[]const u8) ?[]u8 {
    const bin = findDialogBin(allocator) orelse return null;
    defer allocator.free(bin);
    var argv_list: std.ArrayList([]const u8) = .empty;
    defer argv_list.deinit(allocator);
    argv_list.appendSlice(allocator, &.{ bin, "--file-selection", "--title", title }) catch return null;
    if (directory) argv_list.append(allocator, "--directory") catch return null;
    if (save) argv_list.append(allocator, "--save") catch return null;
    if (filename) |f| {
        argv_list.appendSlice(allocator, &.{ "--filename", f }) catch return null;
    }
    var out: [8192]u8 = undefined;
    const res = spawnCapture(allocator, argv_list.items, &out) catch return null;
    if (res.status != 0) return null;
    const trimmed = std.mem.trimEnd(u8, out[0..res.len], "\r\n");
    if (trimmed.len == 0) return null;
    return allocator.dupe(u8, trimmed) catch null;
}

/// Shows `--forms` with one entry and one combo. Returns owned entry string and combo string, or null on cancel/unavailable.
pub fn showForms(
    allocator: std.mem.Allocator,
    title: []const u8,
    text: []const u8,
    entry_label: []const u8,
    combo_label: []const u8,
    combo_values: []const u8,
) ?struct { entry: []u8, combo: []u8 } {
    const bin = findDialogBin(allocator) orelse return null;
    defer allocator.free(bin);
    const argv = [_][]const u8{
        bin,           "--forms",   "--title",        title,
        "--text",      text,        "--add-entry",    entry_label,
        "--add-combo", combo_label, "--combo-values", combo_values,
    };
    var out: [8192]u8 = undefined;
    const res = spawnCapture(allocator, &argv, &out) catch return null;
    if (res.status != 0) return null;
    const line = std.mem.trimEnd(u8, out[0..res.len], "\r\n");
    const bar = std.mem.indexOfScalar(u8, line, '|') orelse return null;
    return .{
        .entry = allocator.dupe(u8, line[0..bar]) catch return null,
        .combo = allocator.dupe(u8, line[bar + 1 ..]) catch return null,
    };
}

pub const Progress = struct {
    allocator: std.mem.Allocator,
    pid: c.pid_t,
    in_fd: i32,
    exited: bool = false,
    cancelled: bool = false,

    pub fn start(allocator: std.mem.Allocator, title: []const u8, text: []const u8) ?*Progress {
        const bin = findDialogBin(allocator) orelse return null;
        defer allocator.free(bin);

        var arena = std.heap.ArenaAllocator.init(allocator);
        defer arena.deinit();
        const argv = [_][]const u8{ bin, "--progress", "--title", title, "--text", text, "--auto-close" };
        const c_argv = cArgv(arena.allocator(), &argv) catch return null;

        var fds: [2]c_int = undefined;
        if (c.pipe(&fds) != 0) return null;

        const pid = c.fork();
        if (pid < 0) {
            _ = c.close(fds[0]);
            _ = c.close(fds[1]);
            return null;
        }
        if (pid == 0) {
            _ = c.close(fds[1]);
            _ = c.dup2(fds[0], c.STDIN_FILENO);
            _ = c.close(fds[0]);
            const devnull = c.open("/dev/null", c.O_RDONLY);
            if (devnull >= 0) {
                _ = c.dup2(devnull, c.STDOUT_FILENO);
                _ = c.dup2(devnull, c.STDERR_FILENO);
                if (devnull > 2) _ = c.close(devnull);
            }
            _ = c.execv(c_argv[0].?, @ptrCast(c_argv));
            c._exit(127);
        }
        _ = c.close(fds[0]);

        const self = allocator.create(Progress) catch {
            _ = c.close(fds[1]);
            return null;
        };
        self.* = .{ .allocator = allocator, .pid = pid, .in_fd = fds[1] };
        return self;
    }

    pub fn setPercent(self: *Progress, pct: u32) void {
        if (self.exited) return;
        var buf: [32]u8 = undefined;
        const s = std.fmt.bufPrint(&buf, "{d}\n", .{@min(pct, 100)}) catch return;
        if (!zutil.writeAll(self.in_fd, s)) self.exited = true;
    }

    /// Shows `done` of `total`, holding at 99% until the caller reports completion.
    pub fn setFraction(self: *Progress, done: u64, total: u64) void {
        if (total > 0) self.setPercent(@intCast(@min(99, (done * 100) / total)));
    }

    pub fn pollCancelled(self: *Progress) bool {
        if (self.exited) return self.cancelled;
        var status: c_int = 0;
        if (c.waitpid(self.pid, &status, c.WNOHANG) != self.pid) return false;
        self.exited = true;
        self.cancelled = zutil.exitCode(status) != 0;
        return self.cancelled;
    }

    pub fn finish(self: *Progress) void {
        _ = c.close(self.in_fd);
        if (!self.exited) _ = c.waitpid(self.pid, null, 0);
        self.allocator.destroy(self);
    }
};
