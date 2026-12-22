// Runtime dialog helper implementing ONLY the md-dialog / zenity subset:
//   md-dialog (if on PATH) -> zenity (if on PATH) -> plain stderr fallback.

const std = @import("std");
const zutil = @import("zutil.zig");
const sz = @import("sevenzip.zig");

const c = @import("c");

pub fn findDialogBin(allocator: std.mem.Allocator) ?[]u8 {
    const path_env = if (c.getenv("PATH")) |p| std.mem.span(p) else return null;
    const candidates = [_][]const u8{ "md-dialog", "zenity" };
    for (candidates) |name| {
        var it = std.mem.splitScalar(u8, path_env, ':');
        while (it.next()) |dir| {
            if (dir.len == 0) continue;
            const full = std.fmt.allocPrint(allocator, "{s}/{s}", .{ dir, name }) catch continue;
            const full_z = zutil.dupeZ(allocator, full) catch {
                allocator.free(full);
                continue;
            };
            defer allocator.free(full_z);
            if (c.access(full_z.ptr, c.X_OK) == 0) {
                return full;
            }
            allocator.free(full);
        }
    }
    return null;
}

fn spawnCapture(allocator: std.mem.Allocator, argv: []const []const u8, out_buf: []u8) !struct { status: i32, len: usize } {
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

        const c_argv = allocator.allocSentinel(?[*:0]const u8, argv.len, null) catch c._exit(127);
        for (argv, 0..) |arg, i| {
            const z = zutil.dupeZ(allocator, arg) catch c._exit(127);
            c_argv[i] = z.ptr;
        }
        _ = c.execv(c_argv[0].?, @ptrCast(c_argv.ptr));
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
    const exit_code: i32 = if ((wstatus & 0x7f) == 0) (wstatus >> 8) & 0xff else -1;
    return .{ .status = exit_code, .len = total };
}

fn writeStderr(msg: []const u8) void {
    var pos: usize = 0;
    while (pos < msg.len) {
        const n = c.write(c.STDERR_FILENO, msg.ptr + pos, msg.len - pos);
        if (n <= 0) break;
        pos += @intCast(n);
    }
}

pub fn showError(allocator: std.mem.Allocator, title: []const u8, text: []const u8) void {
    if (findDialogBin(allocator)) |bin| {
        defer allocator.free(bin);
        var dummy: [16]u8 = undefined;
        const argv = [_][]const u8{ bin, "--error", "--title", title, "--text", text };
        _ = spawnCapture(allocator, &argv, &dummy) catch {};
        return;
    }
    writeStderr("md-archive error: ");
    writeStderr(text);
    writeStderr("\n");
}

pub fn showInfo(allocator: std.mem.Allocator, title: []const u8, text: []const u8) void {
    if (findDialogBin(allocator)) |bin| {
        defer allocator.free(bin);
        var dummy: [16]u8 = undefined;
        const argv = [_][]const u8{ bin, "--info", "--title", title, "--text", text };
        _ = spawnCapture(allocator, &argv, &dummy) catch {};
        return;
    }
    writeStderr(text);
    writeStderr("\n");
}

/// Prompts for a password via md-dialog/zenity `--password --title T`.
/// Writes NUL-terminated password directly into `out_buf` (memory only).
pub fn askPassword(allocator: std.mem.Allocator, title: []const u8, out_buf: []u8) sz.PasswordStatus {
    const bin = findDialogBin(allocator) orelse {
        writeStderr("md-archive: password required (no md-dialog or zenity found on PATH)\n");
        return .unavailable;
    };
    defer allocator.free(bin);

    const argv = [_][]const u8{ bin, "--password", "--title", title };
    var raw: [1024]u8 = undefined;
    defer std.crypto.secureZero(u8, &raw);

    const res = spawnCapture(allocator, &argv, &raw) catch return .unavailable;
    if (res.status == 1) return .cancelled;
    if (res.status != 0) return .unavailable;

    var len = res.len;
    while (len > 0 and (raw[len - 1] == '\n' or raw[len - 1] == '\r')) {
        len -= 1;
    }
    const copy_len = @min(len, out_buf.len -| 1);
    if (out_buf.len == 0) return .unavailable;
    @memcpy(out_buf[0..copy_len], raw[0..copy_len]);
    out_buf[copy_len] = 0;
    return .provided;
}

fn trimNewline(s: []u8) []u8 {
    var len = s.len;
    while (len > 0 and (s[len - 1] == '\n' or s[len - 1] == '\r')) len -= 1;
    return s[0..len];
}

fn spawnCaptureAlloc(allocator: std.mem.Allocator, argv: []const []const u8, out: *std.ArrayList(u8)) !i32 {
    var fds: [2]c_int = undefined;
    if (c.pipe(&fds) != 0) return error.PipeFailed;

    // Pre-build argv before fork to avoid allocation in child.
    var cargv = try allocator.allocSentinel(?[*:0]const u8, argv.len, null);
    defer allocator.free(cargv);
    var zs = try allocator.alloc([:0]u8, argv.len);
    var zcount: usize = 0;
    defer {
        for (zs[0..zcount]) |z| allocator.free(z);
        allocator.free(zs);
    }
    for (argv, 0..) |arg, i| {
        zs[zcount] = try zutil.dupeZ(allocator, arg);
        cargv[i] = zs[zcount].ptr;
        zcount += 1;
    }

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
        _ = c.execv(cargv[0].?, @ptrCast(cargv.ptr));
        c._exit(127);
    }
    _ = c.close(fds[1]);
    var buf: [1024]u8 = undefined;
    while (true) {
        const n = c.read(fds[0], &buf, buf.len);
        if (n <= 0) break;
        try out.appendSlice(allocator, buf[0..@intCast(n)]);
    }
    _ = c.close(fds[0]);
    var wstatus: c_int = 0;
    _ = c.waitpid(pid, &wstatus, 0);
    const code: i32 = if ((wstatus & 0x7f) == 0) (wstatus >> 8) & 0xff else -1;
    return code;
}

pub fn confirmQuestion(allocator: std.mem.Allocator, title: []const u8, text: []const u8) bool {
    const bin = findDialogBin(allocator) orelse return false;
    defer allocator.free(bin);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    const argv = [_][]const u8{ bin, "--question", "--title", title, "--text", text };
    const code = spawnCaptureAlloc(allocator, &argv, &out) catch return false;
    return code == 0;
}

pub fn promptEntry(allocator: std.mem.Allocator, title: []const u8, text: []const u8, default: ?[]const u8) ?[]u8 {
    const bin = findDialogBin(allocator) orelse return null;
    defer allocator.free(bin);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    var argv_list: std.ArrayList([]const u8) = .empty;
    defer argv_list.deinit(allocator);
    argv_list.appendSlice(allocator, &.{ bin, "--entry", "--title", title, "--text", text }) catch return null;
    if (default) |d| {
        argv_list.appendSlice(allocator, &.{ "--entry-text", d }) catch return null;
    }
    const code = spawnCaptureAlloc(allocator, argv_list.items, &out) catch return null;
    if (code != 0) return null;
    const trimmed = trimNewline(out.items);
    return allocator.dupe(u8, trimmed) catch null;
}

pub fn fileSelect(allocator: std.mem.Allocator, title: []const u8, directory: bool, save: bool, filename: ?[]const u8) ?[]u8 {
    const bin = findDialogBin(allocator) orelse return null;
    defer allocator.free(bin);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    var argv_list: std.ArrayList([]const u8) = .empty;
    defer argv_list.deinit(allocator);
    argv_list.appendSlice(allocator, &.{ bin, "--file-selection", "--title", title }) catch return null;
    if (directory) argv_list.append(allocator, "--directory") catch return null;
    if (save) argv_list.append(allocator, "--save") catch return null;
    if (filename) |f| {
        argv_list.appendSlice(allocator, &.{ "--filename", f }) catch return null;
    }
    const code = spawnCaptureAlloc(allocator, argv_list.items, &out) catch return null;
    if (code != 0) return null;
    const trimmed = trimNewline(out.items);
    if (trimmed.len == 0) return null;
    return allocator.dupe(u8, trimmed) catch null;
}

/// Shows `--forms` with one entry and one combo. Returns owned entry string and combo string, or null on cancel/unavailable.
pub const FormsResult = struct { entry: []u8, combo: []u8 };
pub fn showForms(
    allocator: std.mem.Allocator,
    title: []const u8,
    text: []const u8,
    entry_label: []const u8,
    entry_default: []const u8,
    combo_label: []const u8,
    combo_values: []const u8,
) ?FormsResult {
    const bin = findDialogBin(allocator) orelse return null;
    defer allocator.free(bin);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    // md-dialog subset doesn't list --add-entry-text; pass default by pre-filling? Forms spec supports --add-entry LABEL only.
    _ = entry_default;
    const argv = [_][]const u8{
        bin,     "--forms",       "--title",       title,
        "--text", text,           "--add-entry",   entry_label,
        "--add-combo", combo_label, "--combo-values", combo_values,
    };
    const code = spawnCaptureAlloc(allocator, &argv, &out) catch return null;
    if (code != 0) return null;
    const line = trimNewline(out.items);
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
    exit_code: i32 = -1,

    pub fn start(allocator: std.mem.Allocator, title: []const u8, text: []const u8, initial_pct: u32) ?*Progress {
        const bin = findDialogBin(allocator) orelse return null;
        defer allocator.free(bin);

        var fds: [2]c_int = undefined;
        if (c.pipe(&fds) != 0) return null;

        const argv = [_][]const u8{ bin, "--progress", "--title", title, "--text", text, "--auto-close" };
        var cargv: [argv.len + 1:null]?[*:0]const u8 = undefined;
        var zs: [argv.len][:0]u8 = undefined;
        var zcount: usize = 0;
        defer for (zs[0..zcount]) |z| allocator.free(z);
        for (argv, 0..) |a, i| {
            zs[zcount] = zutil.dupeZ(allocator, a) catch {
                _ = c.close(fds[0]);
                _ = c.close(fds[1]);
                return null;
            };
            cargv[i] = zs[zcount].ptr;
            zcount += 1;
        }
        cargv[argv.len] = null;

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
            const devnull = c.open("/dev/null", 0);
            if (devnull >= 0) {
                _ = c.dup2(devnull, c.STDOUT_FILENO);
                _ = c.dup2(devnull, c.STDERR_FILENO);
                if (devnull > 2) _ = c.close(devnull);
            }
            _ = c.execv(cargv[0].?, @ptrCast(&cargv));
            c._exit(127);
        }
        _ = c.close(fds[0]);

        const self = allocator.create(Progress) catch {
            _ = c.close(fds[1]);
            return null;
        };
        self.* = .{ .allocator = allocator, .pid = pid, .in_fd = fds[1] };
        if (initial_pct > 0) self.setPercent(initial_pct);
        return self;
    }

    fn writeRaw(self: *Progress, data: []const u8) void {
        if (self.in_fd < 0 or self.exited) return;
        var off: usize = 0;
        while (off < data.len) {
            const n = c.write(self.in_fd, data.ptr + off, data.len - off);
            if (n <= 0) {
                self.exited = true;
                return;
            }
            off += @intCast(n);
        }
    }

    pub fn setPercent(self: *Progress, pct: u32) void {
        var buf: [32]u8 = undefined;
        const s = std.fmt.bufPrint(&buf, "{d}\n", .{@min(pct, 100)}) catch return;
        self.writeRaw(s);
    }

    pub fn setText(self: *Progress, text: []const u8) void {
        var buf: [1024]u8 = undefined;
        const s = std.fmt.bufPrint(&buf, "# {s}\n", .{text}) catch return;
        self.writeRaw(s);
    }

    pub fn pollCancelled(self: *Progress) bool {
        if (self.exited) return self.cancelled;
        if (self.pid <= 0) return false;
        var status: c_int = 0;
        const r = c.waitpid(self.pid, &status, c.WNOHANG);
        if (r == self.pid) {
            self.exited = true;
            self.exit_code = if ((status & 0x7f) == 0) (status >> 8) & 0xff else -1;
            self.cancelled = self.exit_code != 0;
            return self.cancelled;
        }
        return false;
    }

    pub fn finish(self: *Progress) void {
        if (self.in_fd >= 0) {
            _ = c.close(self.in_fd);
            self.in_fd = -1;
        }
        if (!self.exited and self.pid > 0) {
            var status: c_int = 0;
            _ = c.waitpid(self.pid, &status, 0);
            self.exit_code = if ((status & 0x7f) == 0) (status >> 8) & 0xff else -1;
            self.cancelled = self.exit_code != 0;
        }
        self.allocator.destroy(self);
    }

    pub fn cancel(self: *Progress) void {
        if (!self.exited and self.pid > 0) {
            _ = c.kill(self.pid, c.SIGTERM);
        }
    }
};
