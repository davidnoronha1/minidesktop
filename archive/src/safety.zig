const std = @import("std");
const linux = std.os.linux;

pub const Limits = struct {
    pub const max_path_len: usize = 4096;
    pub const max_entry_count: usize = 1_000_000;
    pub const max_single_entry_size: u64 = 128 * 1024 * 1024 * 1024; // 128 GiB
    pub const default_cache_cap: u64 = 512 * 1024 * 1024; // 512 MiB
};

pub const SafetyError = error{
    UnsafePath,
    PathTooLong,
    EmptyPath,
    OutOfMemory,
};

/// Sanitizes an archive entry path into a clean relative POSIX path.
/// Rejects NUL bytes, leading/embedded `..` traversal components, and empty results.
/// Normalizes backslashes to `/`, strips leading `/` and drive prefixes like `C:`,
/// removes `.` components and duplicate/trailing slashes.
pub fn sanitizeEntryPath(allocator: std.mem.Allocator, raw: []const u8) SafetyError![]u8 {
    if (raw.len == 0) return error.EmptyPath;
    if (raw.len > Limits.max_path_len) return error.PathTooLong;
    if (std.mem.indexOfScalar(u8, raw, 0) != null) return error.UnsafePath;

    // Normalize backslashes and strip Windows drive letter prefix (e.g. "C:\foo")
    var start: usize = 0;
    if (raw.len >= 2 and std.ascii.isAlphabetic(raw[0]) and raw[1] == ':') {
        start = 2;
    }

    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(allocator);

    var comps = std.mem.tokenizeAny(u8, raw[start..], "/\\");
    while (comps.next()) |comp| {
        if (std.mem.eql(u8, comp, ".")) continue;
        if (std.mem.eql(u8, comp, "..")) return error.UnsafePath;
        if (buf.items.len > 0) try buf.append(allocator, '/');
        try buf.appendSlice(allocator, comp);
    }

    if (buf.items.len == 0) return error.EmptyPath;
    if (buf.items.len > Limits.max_path_len) return error.PathTooLong;
    return try buf.toOwnedSlice(allocator);
}

/// Checks a single basename component for FUSE or directory operations.
pub fn isSafeName(name: []const u8) bool {
    if (name.len == 0 or name.len > 255) return false;
    if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) return false;
    for (name) |ch| {
        if (ch == 0 or ch == '/') return false;
    }
    return true;
}

/// Sanitizes an archive filename for use as a mountpoint directory name.
pub fn sanitizeMountLabel(allocator: std.mem.Allocator, raw: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    const max_len: usize = 64;
    for (raw) |ch| {
        if (out.items.len >= max_len) break;
        if (std.ascii.isAlphanumeric(ch) or ch == '.' or ch == '-' or ch == '_') {
            try out.append(allocator, ch);
        } else {
            try out.append(allocator, '_');
        }
    }
    if (out.items.len == 0) {
        try out.appendSlice(allocator, "archive");
    }
    // Avoid leading dots (`.` / `..` / hidden dir)
    if (out.items[0] == '.') out.items[0] = '_';
    return try out.toOwnedSlice(allocator);
}

/// openat2(2) argument block (std has the syscall number but no wrapper, and its own
/// `resolve_beneath` does nothing on Linux).
const open_how = extern struct {
    flags: u64,
    mode: u64,
    resolve: u64,

    const no_symlinks = 0x04;
    const beneath = 0x08;
};

/// Creates or empties the file `rel_path` strictly beneath `root`, and the directories it is in,
/// refusing to follow any symlink along the path or escape via `..`. Needs Linux 5.6.
pub fn createFileBeneath(allocator: std.mem.Allocator, root: std.Io.Dir, rel_path: []const u8) !std.Io.File {
    const clean = try sanitizeEntryPath(allocator, rel_path);
    defer allocator.free(clean);
    try ensureDirBeneath(root, std.fs.path.dirname(clean) orelse "");

    const path_z = try allocator.dupeSentinel(u8, clean, 0);
    defer allocator.free(path_z);
    const flags: linux.O = .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true, .NOFOLLOW = true };
    const how: open_how = .{
        .flags = @as(u32, @bitCast(flags)),
        .mode = 0o644,
        .resolve = open_how.beneath | open_how.no_symlinks,
    };
    const rc = linux.syscall4(
        .openat2,
        @bitCast(@as(isize, root.handle)),
        @intFromPtr(path_z.ptr),
        @intFromPtr(&how),
        @sizeOf(open_how),
    );
    return switch (linux.errno(rc)) {
        .SUCCESS => .{ .handle = @intCast(rc), .flags = .{ .nonblocking = false } },
        .LOOP, .XDEV => error.UnsafePath,
        .ISDIR => error.IsDir,
        .ACCES, .PERM => error.AccessDenied,
        .NOENT => error.FileNotFound,
        else => error.IoError,
    };
}

/// Creates the directory `rel_path` beneath `root` without following symlinks.
pub fn ensureDirBeneath(root: std.Io.Dir, rel_path: []const u8) !void {
    const io = @import("zutil.zig").io;
    var dir = root;
    defer if (dir.handle != root.handle) dir.close(io);
    var it = std.mem.tokenizeScalar(u8, rel_path, '/');
    while (it.next()) |name| {
        if (std.mem.eql(u8, name, "..")) return error.UnsafePath;
        dir.createDir(io, name, .fromMode(0o755)) catch |err| if (err != error.PathAlreadyExists) return err;
        const next = dir.openDir(io, name, .{ .follow_symlinks = false }) catch return error.UnsafePath;
        if (dir.handle != root.handle) dir.close(io);
        dir = next;
    }
}

test "sanitizeEntryPath blocks traversal and normalizes" {
    const a = std.testing.allocator;
    try std.testing.expectError(error.UnsafePath, sanitizeEntryPath(a, "../etc/passwd"));
    try std.testing.expectError(error.UnsafePath, sanitizeEntryPath(a, "a/../../b"));
    try std.testing.expectError(error.UnsafePath, sanitizeEntryPath(a, "a/..\\b"));
    try std.testing.expectError(error.UnsafePath, sanitizeEntryPath(a, "foo\x00bar"));
    try std.testing.expectError(error.EmptyPath, sanitizeEntryPath(a, "/"));
    try std.testing.expectError(error.EmptyPath, sanitizeEntryPath(a, "././"));

    const p1 = try sanitizeEntryPath(a, "/leading/slash//file.txt");
    defer a.free(p1);
    try std.testing.expectEqualStrings("leading/slash/file.txt", p1);

    const p2 = try sanitizeEntryPath(a, "C:\\dir\\sub\\file.txt");
    defer a.free(p2);
    try std.testing.expectEqualStrings("dir/sub/file.txt", p2);

    const p3 = try sanitizeEntryPath(a, "unicodé dir/fílè.txt");
    defer a.free(p3);
    try std.testing.expectEqualStrings("unicodé dir/fílè.txt", p3);
}
