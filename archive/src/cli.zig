// What the commands in cmd/ share: arguments, messages, and opening archives with a password.

const std = @import("std");
const zutil = @import("zutil.zig");
const sz = @import("sevenzip.zig");
const dialog = @import("dialog.zig");
const volume = @import("volume.zig");
const fuse_mount = @import("fuse_mount.zig");

const c = @import("c");

const Alloc = std.mem.Allocator;

/// Splits arguments into options and paths; everything after `--` is a path.
pub const Args = struct {
    rest: []const []const u8,
    end_opts: bool = false,

    pub const Arg = union(enum) { option: []const u8, path: []const u8 };

    pub fn next(self: *Args) ?Arg {
        const a = self.value() orelse return null;
        if (self.end_opts or !std.mem.startsWith(u8, a, "-")) return .{ .path = a };
        if (!std.mem.eql(u8, a, "--")) return .{ .option = a };
        self.end_opts = true;
        return self.next();
    }

    /// The next argument as it is, for options that take a value.
    pub fn value(self: *Args) ?[]const u8 {
        if (self.rest.len == 0) return null;
        defer self.rest = self.rest[1..];
        return self.rest[0];
    }
};

pub fn stderrPrint(comptime fmt: []const u8, args: anytype) void {
    print(.stderr(), fmt, args);
}

pub fn stdoutPrint(comptime fmt: []const u8, args: anytype) void {
    print(.stdout(), fmt, args);
}

fn print(file: std.Io.File, comptime fmt: []const u8, args: anytype) void {
    var buf: [4096]u8 = undefined;
    var writer = file.writerStreaming(zutil.io, &buf);
    writer.interface.print(fmt, args) catch return;
    writer.interface.flush() catch return;
}

/// Reports an error on stderr with --no-dialog, otherwise in a dialog.
pub fn report(allocator: Alloc, no_dialog: bool, comptime fmt: []const u8, args: anytype) void {
    const owned = std.fmt.allocPrint(allocator, fmt, args) catch null;
    defer if (owned) |m| allocator.free(m);
    const msg = owned orelse "out of memory";
    if (no_dialog) stderrPrint("md-archive: {s}\n", .{msg}) else dialog.showError(allocator, "md-archive", msg);
}

pub fn friendlyError(e: anyerror, detail: []const u8) []const u8 {
    return switch (e) {
        error.MissingVolume => "missing archive volume (first volume not found)",
        error.WrongPassword => "wrong password or encrypted headers",
        error.Cancelled => "cancelled",
        error.FileNotFound => "file not found",
        error.IoError => if (detail.len > 0 and !std.mem.eql(u8, detail, "unrecognized or invalid archive format")) detail else "I/O error",
        error.NotArchive => "not a recognized archive",
        error.OpenFailed => if (detail.len > 0) detail else "failed to open archive",
        error.Unsupported => if (detail.len > 0) detail else "unsupported archive",
        else => if (detail.len > 0) detail else @errorName(e),
    };
}

/// The real path to open for `path`: its first volume if it is a later one.
pub fn archiveRealPath(allocator: Alloc, path: []const u8) ![]u8 {
    const first = try volume.resolveFirstVolume(allocator, path);
    defer allocator.free(first);
    return fuse_mount.realpathAlloc(allocator, first);
}

/// Reports a missing volume and fails if `path` is part of an incomplete set.
pub fn ensureNotMissingVolume(allocator: Alloc, path: []const u8, no_dialog: bool) !void {
    var hint: []const u8 = "\nOpen the first volume of the archive instead.";
    const missing = try volume.missingFirstVolumeName(allocator, path) orelse blk: {
        hint = "";
        break :blk try volume.checkSplitGap(allocator, path) orelse return;
    };
    defer allocator.free(missing);
    var buf: [1024]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, "Missing volume: {s}{s}", .{ missing, hint }) catch "Missing archive volume";
    if (no_dialog) stderrPrint("md-archive error: {s}\n", .{msg}) else dialog.showError(allocator, "md-archive", msg);
    return error.MissingVolume;
}

/// Asks for a password in a dialog. An empty one counts as cancelled. Free with zutil.freeSecret.
pub fn promptPassword(allocator: Alloc, title: []const u8) error{ Cancelled, Unavailable }![]u8 {
    var buf: [1024]u8 = undefined;
    defer std.crypto.secureZero(u8, &buf);
    switch (dialog.askPassword(allocator, title, &buf)) {
        .provided => {},
        .cancelled => return error.Cancelled,
        .unavailable => return error.Unavailable,
    }
    const pw = std.mem.sliceTo(&buf, 0);
    if (pw.len == 0) return error.Cancelled;
    return allocator.dupe(u8, pw) catch error.Unavailable;
}

/// The password typed for one archive, kept for further opens and extraction.
pub const Password = struct {
    allocator: Alloc,
    archive_path: []const u8,
    value: ?[]u8 = null,
    failed_once: bool = false,

    pub fn deinit(self: *Password) void {
        self.set(null);
    }

    pub fn set(self: *Password, value: ?[]u8) void {
        if (self.value) |old| zutil.freeSecret(self.allocator, old);
        self.value = value;
    }

    /// Gives 7-Zip the known password, asking when there is none or it was wrong.
    pub fn provider(self: *Password) sz.PasswordProvider {
        return .{ .ctx = self, .func = provide };
    }

    fn provide(ctx: ?*anyopaque, out_buf: []u8) sz.PasswordStatus {
        const self: *Password = @ptrCast(@alignCast(ctx.?));
        if (self.value == null or self.failed_once) {
            const name = zutil.basename(self.archive_path);
            const title = (if (self.failed_once)
                std.fmt.allocPrint(self.allocator, "Wrong password — retry for {s}", .{name})
            else
                std.fmt.allocPrint(self.allocator, "{s} needs a password", .{name})) catch return .unavailable;
            defer self.allocator.free(title);
            self.set(promptPassword(self.allocator, title) catch |e| return switch (e) {
                error.Cancelled => .cancelled,
                error.Unavailable => .unavailable,
            });
            self.failed_once = false;
        }
        return sz.providePassword(out_buf, self.value.?);
    }

    /// Opens the archive, asking for the password up to five times.
    pub fn openArchive(self: *Password, err_buf: []u8) !sz.Archive {
        const prov = self.provider();
        var attempt: usize = 1;
        while (true) : (attempt += 1) {
            return sz.Archive.open(self.allocator, self.archive_path, &prov, err_buf) catch |err| {
                if (err != error.WrongPassword or attempt == 5) return err;
                self.failed_once = true;
                continue;
            };
        }
    }
};
