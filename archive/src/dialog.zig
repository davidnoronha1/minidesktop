// Runtime dialog helper implementing ONLY the md-dialog / zenity subset:
//   md-dialog (if on PATH) -> zenity (if on PATH) -> plain stderr fallback.

const std = @import("std");
const zutil = @import("zutil.zig");
const sz = @import("sevenzip.zig");

/// Runs md-dialog, or zenity if there is none, and returns its exit code and output, which
/// the caller frees with `zutil.freeSecret`. The error is FileNotFound if there is neither.
fn run(allocator: std.mem.Allocator, args: []const []const u8) !struct { code: u8, out: []u8 } {
    // Room for any answer from the start, so that a password isn't left behind in smaller buffers.
    const limit = 8192;
    const argv = try std.mem.concat(allocator, []const u8, &.{ &.{""}, args });
    defer allocator.free(argv);
    for ([_][]const u8{ "md-dialog", "zenity" }) |name| {
        argv[0] = name;
        const result = std.process.run(allocator, zutil.io, .{
            .argv = argv,
            .stdout_limit = .limited(limit),
            .reserve_amount = limit,
        }) catch |err| switch (err) {
            error.FileNotFound => continue,
            else => return err,
        };
        allocator.free(result.stderr);
        return .{ .code = if (result.term == .exited) result.term.exited else 255, .out = result.stdout };
    }
    return error.FileNotFound;
}

pub fn showError(allocator: std.mem.Allocator, title: []const u8, text: []const u8) void {
    const res = run(allocator, &.{ "--error", "--title", title, "--text", text }) catch {
        std.debug.print("md-archive error: {s}\n", .{text});
        return;
    };
    allocator.free(res.out);
}

/// Prompts for a password and writes it NUL-terminated into `out_buf` (memory only).
pub fn askPassword(allocator: std.mem.Allocator, title: []const u8, out_buf: []u8) sz.PasswordStatus {
    const res = run(allocator, &.{ "--password", "--title", title }) catch |err| {
        if (err == error.FileNotFound) {
            std.debug.print("md-archive: password required (no md-dialog or zenity found on PATH)\n", .{});
        }
        return .unavailable;
    };
    defer zutil.freeSecret(allocator, res.out);
    if (res.code == 1) return .cancelled;
    if (res.code != 0 or out_buf.len == 0) return .unavailable;
    return sz.providePassword(out_buf, std.mem.trimEnd(u8, res.out, "\r\n"));
}

pub fn confirmQuestion(allocator: std.mem.Allocator, title: []const u8, text: []const u8) bool {
    const res = run(allocator, &.{ "--question", "--title", title, "--text", text }) catch return false;
    defer allocator.free(res.out);
    return res.code == 0;
}

/// Asks for a folder. Null if cancelled.
pub fn selectFolder(allocator: std.mem.Allocator, title: []const u8) ?[]u8 {
    const res = run(allocator, &.{ "--file-selection", "--title", title, "--directory" }) catch return null;
    defer allocator.free(res.out);
    const path = std.mem.trimEnd(u8, res.out, "\r\n");
    if (res.code != 0 or path.len == 0) return null;
    return allocator.dupe(u8, path) catch null;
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
    const res = run(allocator, &.{
        "--forms",     "--title",   title,         "--text",    text,
        "--add-entry", entry_label, "--add-combo", combo_label, "--combo-values",
        combo_values,
    }) catch return null;
    defer allocator.free(res.out);
    if (res.code != 0) return null;
    const line = std.mem.trimEnd(u8, res.out, "\r\n");
    const bar = std.mem.indexOfScalar(u8, line, '|') orelse return null;
    return .{
        .entry = allocator.dupe(u8, line[0..bar]) catch return null,
        .combo = allocator.dupe(u8, line[bar + 1 ..]) catch return null,
    };
}

pub const Progress = struct {
    allocator: std.mem.Allocator,
    child: std.process.Child,
    exited: bool = false,
    cancelled: bool = false,

    pub fn start(allocator: std.mem.Allocator, title: []const u8, text: []const u8) ?*Progress {
        const child = for ([_][]const u8{ "md-dialog", "zenity" }) |name| {
            break std.process.spawn(zutil.io, .{
                .argv = &.{ name, "--progress", "--title", title, "--text", text, "--auto-close" },
                .stdin = .pipe,
                .stdout = .ignore,
                .stderr = .ignore,
            }) catch continue;
        } else return null;
        const self = allocator.create(Progress) catch {
            var unwanted = child;
            unwanted.kill(zutil.io);
            return null;
        };
        self.* = .{ .allocator = allocator, .child = child };
        return self;
    }

    pub fn setPercent(self: *Progress, pct: u32) void {
        if (self.exited) return;
        var buf: [32]u8 = undefined;
        const s = std.fmt.bufPrint(&buf, "{d}\n", .{@min(pct, 100)}) catch return;
        self.child.stdin.?.writeStreamingAll(zutil.io, s) catch {
            self.exited = true;
        };
    }

    /// Shows `done` of `total`, holding at 99% until the caller reports completion.
    pub fn setFraction(self: *Progress, done: u64, total: u64) void {
        if (total > 0) self.setPercent(@intCast(@min(99, (done * 100) / total)));
    }

    pub fn pollCancelled(self: *Progress) bool {
        if (zutil.exitCode(&self.child)) |code| {
            self.exited = true;
            self.cancelled = code != 0;
        }
        return self.cancelled;
    }

    pub fn finish(self: *Progress) void {
        self.child.stdin.?.close(zutil.io);
        self.child.stdin = null;
        if (self.child.id != null) _ = self.child.wait(zutil.io) catch {};
        self.allocator.destroy(self);
    }
};
