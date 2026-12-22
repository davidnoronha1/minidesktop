const std = @import("std");
const zutil = @import("zutil.zig");
const linux = std.os.linux;

pub const Limits = struct {
    pub const max_path_len: usize = 4096;
    pub const max_entry_count: usize = 1_000_000;
    pub const max_single_entry_size: u64 = 128 * 1024 * 1024 * 1024; // 128 GiB
    pub const max_total_extract_bytes: u64 = 256 * 1024 * 1024 * 1024; // 256 GiB
    pub const default_cache_cap: u64 = 512 * 1024 * 1024; // 512 MiB
    pub const max_cached_entry_bytes: u64 = 256 * 1024 * 1024; // 256 MiB per file in cache
};

pub const SafetyError = error{
    UnsafePath,
    PathTooLong,
    EmptyPath,
    EntryTooLarge,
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

    var i: usize = start;
    while (i < raw.len) {
        // Skip separators
        while (i < raw.len and (raw[i] == '/' or raw[i] == '\\')) : (i += 1) {}
        if (i >= raw.len) break;
        const comp_start = i;
        while (i < raw.len and raw[i] != '/' and raw[i] != '\\') : (i += 1) {}
        const comp = raw[comp_start..i];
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

pub fn checkEntrySize(size: u64) SafetyError!void {
    if (size > Limits.max_single_entry_size) return error.EntryTooLarge;
}

/// Linux openat2 syscall wrapper with RESOLVE_BENEATH | RESOLVE_NO_SYMLINKS.
const open_how = extern struct {
    flags: u64,
    mode: u64,
    resolve: u64,
};

const RESOLVE_NO_SYMLINKS: u64 = 0x04;
const RESOLVE_BENEATH: u64 = 0x08;
const SYS_openat2: usize = 437; // x86_64/arm64 Linux

fn rawOpenat2(dirfd: i32, path_z: [*:0]const u8, how: *const open_how) i32 {
    const rc = linux.syscall4(
        @enumFromInt(SYS_openat2),
        @bitCast(@as(isize, dirfd)),
        @intFromPtr(path_z),
        @intFromPtr(how),
        @sizeOf(open_how),
    );
    const signed: isize = @bitCast(rc);
    if (signed < 0) return @intCast(signed);
    return @intCast(signed);
}

const c = @import("c");

/// Opens `rel_path` strictly beneath `dirfd`, refusing to follow any symlink along
/// the path or escape via `..`. Uses openat2(RESOLVE_BENEATH | RESOLVE_NO_SYMLINKS)
/// with a component-by-component openat(O_NOFOLLOW) fallback.
pub fn openFileBeneathNoFollow(
    allocator: std.mem.Allocator,
    dirfd: i32,
    rel_path: []const u8,
    create_parents: bool,
    mode: u32,
) !i32 {
    const clean = try sanitizeEntryPath(allocator, rel_path);
    defer allocator.free(clean);

    // Ensure parent directories exist if requested
    if (create_parents) {
        try ensureParentDirsBeneath(dirfd, clean);
    }

    const path_z = try zutil.dupeZ(allocator, clean);
    defer allocator.free(path_z);

    const flags: u64 = @intCast(c.O_WRONLY | c.O_CREAT | c.O_TRUNC | c.O_CLOEXEC | c.O_NOFOLLOW);
    const how = open_how{
        .flags = flags,
        .mode = mode,
        .resolve = RESOLVE_BENEATH | RESOLVE_NO_SYMLINKS,
    };
    const r = rawOpenat2(dirfd, path_z.ptr, &how);
    if (r >= 0) return r;
    if (r != -c.ENOSYS) {
        return switch (-r) {
            c.ELOOP, c.EXDEV => error.UnsafePath,
            c.EISDIR => error.IsDir,
            c.EACCES, c.EPERM => error.AccessDenied,
            c.ENOENT => error.FileNotFound,
            else => error.IoError,
        };
    }

    // Fallback: walk directory components with openat(O_NOFOLLOW | O_DIRECTORY)
    var cur_fd = dirfd;
    var owned = false;
    defer if (owned) {
        _ = c.close(cur_fd);
    };

    var it = std.mem.splitScalar(u8, clean, '/');
    var prev = it.next() orelse return error.EmptyPath;
    while (it.next()) |next| {
        const seg_z = try zutil.dupeZ(allocator, prev);
        defer allocator.free(seg_z);
        const nxt_fd = c.openat(cur_fd, seg_z.ptr, c.O_RDONLY | c.O_DIRECTORY | c.O_NOFOLLOW | c.O_CLOEXEC);
        if (nxt_fd < 0) return error.UnsafePath;
        if (owned) _ = c.close(cur_fd);
        cur_fd = nxt_fd;
        owned = true;
        prev = next;
    }

    const leaf_z = try zutil.dupeZ(allocator, prev);
    defer allocator.free(leaf_z);
    const fd = c.openat(cur_fd, leaf_z.ptr, c.O_WRONLY | c.O_CREAT | c.O_TRUNC | c.O_NOFOLLOW | c.O_CLOEXEC, mode);
    if (fd < 0) return error.UnsafePath;
    return fd;
}

pub fn ensureDirBeneath(dirfd: i32, rel_path: []const u8) !void {
    if (rel_path.len == 0) return;
    var cur_fd = dirfd;
    var owned = false;
    defer if (owned) {
        _ = c.close(cur_fd);
    };

    var it = std.mem.splitScalar(u8, rel_path, '/');
    while (it.next()) |seg| {
        if (seg.len == 0 or std.mem.eql(u8, seg, ".")) continue;
        if (std.mem.eql(u8, seg, "..")) return error.UnsafePath;
        var seg_buf: [256]u8 = undefined;
        if (seg.len >= seg_buf.len) return error.PathTooLong;
        @memcpy(seg_buf[0..seg.len], seg);
        seg_buf[seg.len] = 0;
        const seg_z: [*:0]const u8 = @ptrCast(&seg_buf);

        const mk = c.mkdirat(cur_fd, seg_z, 0o755);
        if (mk != 0 and std.c._errno().* != c.EEXIST) {
            return error.IoError;
        }
        const nxt = c.openat(cur_fd, seg_z, c.O_RDONLY | c.O_DIRECTORY | c.O_NOFOLLOW | c.O_CLOEXEC);
        if (nxt < 0) return error.UnsafePath;
        if (owned) _ = c.close(cur_fd);
        cur_fd = nxt;
        owned = true;
    }
}

fn ensureParentDirsBeneath(dirfd: i32, clean_rel_path: []const u8) !void {
    if (std.mem.lastIndexOfScalar(u8, clean_rel_path, '/')) |slash| {
        try ensureDirBeneath(dirfd, clean_rel_path[0..slash]);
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
