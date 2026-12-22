const std = @import("std");
const aerogel = @import("aerogel");
const linux = std.os.linux;

const PATH_MAX: usize = 4096;

extern "c" fn realpath(path: [*:0]const u8, resolved_path: [*]u8) ?[*:0]u8;
extern "c" fn fchmod(fd: c_int, mode: std.c.mode_t) c_int;
extern "c" fn chmod(path: [*:0]const u8, mode: std.c.mode_t) c_int;
extern "c" fn fsync(fd: c_int) c_int;
extern "c" fn rename(oldpath: [*:0]const u8, newpath: [*:0]const u8) c_int;
extern "c" fn unlink(path: [*:0]const u8) c_int;
extern "c" fn getpid() c_int;

// ---------------------------------------------------------------------------
// Wire schemas (pure-Zig flat arena via runtime/aerogel.zig)
// ---------------------------------------------------------------------------

pub const PathRequest = extern struct {
    path: aerogel.String,
    prev_token: aerogel.String,
};

pub const TokenRequest = extern struct {
    token: aerogel.String,
};

pub const RevokeResult = extern struct {
    ok: bool,
};

pub const FileStatResult = extern struct {
    ok: bool,
    exists: bool,
    size: u64,
    mtime_ms: i64,
    mode: u32,
    etag: aerogel.String,
    error_msg: aerogel.String,
};

/// Returns metadata + a capability token for `/_aerogel/file/<token>` (no blob bytes).
pub const OpenFileResult = extern struct {
    ok: bool,
    path: aerogel.String,
    token: aerogel.String,
    etag: aerogel.String,
    size: u64,
    mtime_ms: i64,
    mode: u32,
    error_msg: aerogel.String,
};

/// Used only for Save As Copy (creating a destination path that has no grant yet).
/// In-place saves stream over `PUT /_aerogel/file/<token>`.
pub const SaveFileRequest = extern struct {
    path: aerogel.String,
    data: aerogel.Bytes,
    expected_mtime_ms: i64,
    expected_size: u64,
    force: bool,
    create_new: bool,
};

pub const SaveFileResult = extern struct {
    ok: bool,
    conflict: bool,
    path: aerogel.String,
    token: aerogel.String,
    etag: aerogel.String,
    size: u64,
    mtime_ms: i64,
    mode: u32,
    current_size: u64,
    current_mtime_ms: i64,
    error_msg: aerogel.String,
};

// ---------------------------------------------------------------------------
// POSIX helpers
// ---------------------------------------------------------------------------

const StatInfo = struct {
    dev: u64,
    ino: u64,
    size: u64,
    mtime_sec: i64,
    mtime_nsec: u32,
    mode: u32,
    is_dir: bool,

    fn mtimeMs(self: StatInfo) i64 {
        return self.mtime_sec * 1000 + @divTrunc(@as(i64, self.mtime_nsec), 1_000_000);
    }

    fn formatEtag(self: StatInfo, buf: *[96]u8) []const u8 {
        return std.fmt.bufPrint(
            buf,
            "{x}-{x}-{x}-{x}-{x}",
            .{ self.dev, self.ino, self.size, self.mtime_sec, self.mtime_nsec },
        ) catch "";
    }
};

var temp_seq = std.atomic.Value(u64).init(1);

fn toZ(buf: *[PATH_MAX]u8, s: []const u8) ![:0]const u8 {
    if (s.len == 0) return error.EmptyPath;
    if (s.len >= buf.len) return error.NameTooLong;
    if (std.mem.indexOfScalar(u8, s, 0) != null) return error.InvalidPath;
    @memcpy(buf[0..s.len], s);
    buf[s.len] = 0;
    return buf[0..s.len :0];
}

fn statInfoFromStatx(st: *const linux.Statx) StatInfo {
    const mode: u32 = @intCast(st.mode);
    const dev: u64 = (@as(u64, st.dev_major) << 32) | st.dev_minor;
    return .{
        .dev = dev,
        .ino = st.ino,
        .size = st.size,
        .mtime_sec = st.mtime.sec,
        .mtime_nsec = st.mtime.nsec,
        .mode = mode & 0o7777,
        .is_dir = linux.S.ISDIR(mode),
    };
}

fn errnoFromRc(rc: usize) linux.E {
    return linux.errno(rc);
}

fn statPathZ(path_z: [*:0]const u8) union(enum) { ok: StatInfo, missing, err: c_int } {
    var st: linux.Statx = undefined;
    const mask = linux.STATX{ .TYPE = true, .MODE = true, .SIZE = true, .MTIME = true, .INO = true };
    const rc = linux.statx(linux.AT.FDCWD, path_z, 0, mask, &st);
    const e = errnoFromRc(rc);
    if (e != .SUCCESS) {
        if (e == .NOENT) return .missing;
        return .{ .err = @intFromEnum(e) };
    }
    return .{ .ok = statInfoFromStatx(&st) };
}

fn resolveRealPath(path_z: [*:0]const u8, out_buf: *[PATH_MAX]u8) ?[]const u8 {
    if (realpath(path_z, out_buf)) |p| {
        return std.mem.span(p);
    }
    return null;
}

fn errnoText(err_no: c_int, buf: []u8) []const u8 {
    const e: linux.E = @enumFromInt(@as(u16, @intCast(if (err_no < 0) 0 else err_no)));
    return std.fmt.bufPrint(buf, "errno {d} ({s})", .{
        err_no,
        switch (e) {
            .NOENT => "No such file or directory",
            .ACCES => "Permission denied",
            .PERM => "Operation not permitted",
            .ISDIR => "Is a directory",
            .NOSPC => "No space left on device",
            .ROFS => "Read-only file system",
            .NAMETOOLONG => "File name too long",
            .EXIST => "File exists",
            .LOOP => "Symlink refused",
            else => "OS error",
        },
    }) catch "OS error";
}

fn writeAllFd(fd: c_int, data: []const u8) !void {
    var off: usize = 0;
    while (off < data.len) {
        const n = std.c.write(fd, data.ptr + off, data.len - off);
        if (n < 0) {
            const e = std.c.errno(n);
            if (e == .INTR) continue;
            return error.WriteFailed;
        }
        off += @intCast(n);
    }
}

fn openTempExclusive(path_z: [*:0]const u8, mode: std.c.mode_t) union(enum) { fd: c_int, err: c_int } {
    const rc = linux.openat(linux.AT.FDCWD, path_z, .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true, .NOFOLLOW = true, .CLOEXEC = true }, mode);
    const e = errnoFromRc(rc);
    if (e != .SUCCESS) return .{ .err = @intFromEnum(e) };
    return .{ .fd = @intCast(rc) };
}

fn fsyncParentDir(dir_path: []const u8) void {
    var dir_buf: [PATH_MAX]u8 = undefined;
    const dir_z = toZ(&dir_buf, if (dir_path.len == 0) "." else dir_path) catch return;
    const rc = linux.openat(linux.AT.FDCWD, dir_z.ptr, .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .CLOEXEC = true }, 0);
    if (errnoFromRc(rc) == .SUCCESS) {
        const dfd: c_int = @intCast(rc);
        _ = fsync(dfd);
        _ = std.c.close(dfd);
    }
}

// ---------------------------------------------------------------------------
// Exported native functions
// ---------------------------------------------------------------------------

fn revokeFile(arena: *aerogel.Arena, input: *const TokenRequest, raw_in: []const u8) !RevokeResult {
    _ = arena;
    const tok = input.token.slice(raw_in);
    var tok_buf: [PATH_MAX]u8 = undefined;
    const tok_z = toZ(&tok_buf, tok) catch return .{ .ok = false };
    return .{ .ok = aerogel.ag_file_revoke(tok_z.ptr) };
}

fn statFile(arena: *aerogel.Arena, input: *const PathRequest, raw_in: []const u8) !FileStatResult {
    const path = input.path.slice(raw_in);
    var path_buf: [PATH_MAX]u8 = undefined;
    const path_z = toZ(&path_buf, path) catch {
        return .{
            .ok = false,
            .exists = false,
            .size = 0,
            .mtime_ms = 0,
            .mode = 0,
            .etag = try arena.string(""),
            .error_msg = try arena.string("Invalid path"),
        };
    };

    switch (statPathZ(path_z.ptr)) {
        .ok => |info| {
            var etag_buf: [96]u8 = undefined;
            return .{
                .ok = true,
                .exists = true,
                .size = info.size,
                .mtime_ms = info.mtimeMs(),
                .mode = info.mode,
                .etag = try arena.string(info.formatEtag(&etag_buf)),
                .error_msg = try arena.string(""),
            };
        },
        .missing => return .{
            .ok = true,
            .exists = false,
            .size = 0,
            .mtime_ms = 0,
            .mode = 0,
            .etag = try arena.string(""),
            .error_msg = try arena.string(""),
        },
        .err => |e| {
            var msg_buf: [128]u8 = undefined;
            return .{
                .ok = false,
                .exists = false,
                .size = 0,
                .mtime_ms = 0,
                .mode = 0,
                .etag = try arena.string(""),
                .error_msg = try arena.string(errnoText(e, &msg_buf)),
            };
        },
    }
}

fn openFile(arena: *aerogel.Arena, input: *const PathRequest, raw_in: []const u8) !OpenFileResult {
    const req_path = input.path.slice(raw_in);
    const prev_tok = input.prev_token.slice(raw_in);

    var path_buf: [PATH_MAX]u8 = undefined;
    const path_z = toZ(&path_buf, req_path) catch {
        return .{
            .ok = false,
            .path = try arena.string(req_path),
            .token = try arena.string(""),
            .etag = try arena.string(""),
            .size = 0,
            .mtime_ms = 0,
            .mode = 0,
            .error_msg = try arena.string("Invalid path"),
        };
    };

    const st = switch (statPathZ(path_z.ptr)) {
        .ok => |info| info,
        .missing => return .{
            .ok = false,
            .path = try arena.string(req_path),
            .token = try arena.string(""),
            .etag = try arena.string(""),
            .size = 0,
            .mtime_ms = 0,
            .mode = 0,
            .error_msg = try arena.string("errno 2 (No such file or directory)"),
        },
        .err => |e| {
            var msg_buf: [128]u8 = undefined;
            return .{
                .ok = false,
                .path = try arena.string(req_path),
                .token = try arena.string(""),
                .etag = try arena.string(""),
                .size = 0,
                .mtime_ms = 0,
                .mode = 0,
                .error_msg = try arena.string(errnoText(e, &msg_buf)),
            };
        },
    };

    if (st.is_dir) {
        return .{
            .ok = false,
            .path = try arena.string(req_path),
            .token = try arena.string(""),
            .etag = try arena.string(""),
            .size = 0,
            .mtime_ms = 0,
            .mode = 0,
            .error_msg = try arena.string("Path is a directory"),
        };
    }

    var real_buf: [PATH_MAX]u8 = undefined;
    const canon_path = resolveRealPath(path_z.ptr, &real_buf) orelse req_path;
    var canon_buf: [PATH_MAX]u8 = undefined;
    const canon_z = toZ(&canon_buf, canon_path) catch path_z;

    var token_buf: [aerogel.AG_FILE_TOKEN_LEN]u8 = undefined;
    if (!aerogel.ag_file_grant(canon_z.ptr, aerogel.AG_FILE_READ | aerogel.AG_FILE_WRITE, &token_buf)) {
        return .{
            .ok = false,
            .path = try arena.string(canon_path),
            .token = try arena.string(""),
            .etag = try arena.string(""),
            .size = 0,
            .mtime_ms = 0,
            .mode = 0,
            .error_msg = try arena.string("Host refused file grant (check permissions / symlink)"),
        };
    }

    // Revoke previous document's grant once the replacement succeeded.
    if (prev_tok.len > 0) {
        var prev_buf: [PATH_MAX]u8 = undefined;
        if (toZ(&prev_buf, prev_tok)) |prev_z| {
            _ = aerogel.ag_file_revoke(prev_z.ptr);
        } else |_| {}
    }

    var etag_buf: [96]u8 = undefined;
    return .{
        .ok = true,
        .path = try arena.string(canon_path),
        .token = try arena.string(&token_buf),
        .etag = try arena.string(st.formatEtag(&etag_buf)),
        .size = st.size,
        .mtime_ms = st.mtimeMs(),
        .mode = st.mode,
        .error_msg = try arena.string(""),
    };
}

const AtomicSaveOutcome = struct {
    ok: bool,
    conflict: bool,
    size: u64 = 0,
    mtime_ms: i64 = 0,
    mode: u32 = 0,
    etag_buf: [96]u8 = undefined,
    etag_len: usize = 0,
    current_size: u64 = 0,
    current_mtime_ms: i64 = 0,
    error_buf: [160]u8 = undefined,
    error_len: usize = 0,

    fn errMsg(self: *const @This()) []const u8 {
        return self.error_buf[0..self.error_len];
    }

    fn etagStr(self: *const @This()) []const u8 {
        return self.etag_buf[0..self.etag_len];
    }
};

fn setErr(out: *AtomicSaveOutcome, msg: []const u8) void {
    const n = @min(msg.len, out.error_buf.len);
    @memcpy(out.error_buf[0..n], msg[0..n]);
    out.error_len = n;
}

fn atomicSaveFile(
    target_path: []const u8,
    bytes: []const u8,
    expected_mtime_ms: i64,
    expected_size: u64,
    force: bool,
    create_new: bool,
) AtomicSaveOutcome {
    var out: AtomicSaveOutcome = .{ .ok = false, .conflict = false };

    var target_buf: [PATH_MAX]u8 = undefined;
    const target_z = toZ(&target_buf, target_path) catch {
        setErr(&out, "Invalid target path");
        return out;
    };

    var preserve_mode: std.c.mode_t = 0o644;
    switch (statPathZ(target_z.ptr)) {
        .ok => |info| {
            if (info.is_dir) {
                setErr(&out, "Target path is a directory");
                return out;
            }
            preserve_mode = @intCast(info.mode);
            if (!force) {
                if (create_new) {
                    out.conflict = true;
                    out.current_size = info.size;
                    out.current_mtime_ms = info.mtimeMs();
                    setErr(&out, "Destination file already exists");
                    return out;
                }
                if (expected_mtime_ms > 0 and
                    (info.mtimeMs() != expected_mtime_ms or info.size != expected_size))
                {
                    out.conflict = true;
                    out.current_size = info.size;
                    out.current_mtime_ms = info.mtimeMs();
                    setErr(&out, "File was modified externally since it was opened");
                    return out;
                }
            }
        },
        .missing => {},
        .err => |e| {
            out.error_len = errnoText(e, &out.error_buf).len;
            return out;
        },
    }

    const dir_path = std.fs.path.dirname(target_path) orelse ".";
    const base_name = std.fs.path.basename(target_path);

    var tmp_buf: [PATH_MAX]u8 = undefined;
    var tmp_fd: c_int = -1;
    var tmp_path_z: [:0]const u8 = "";
    const pid: c_int = getpid();

    var attempt: usize = 0;
    while (attempt < 16) : (attempt += 1) {
        const seq = temp_seq.fetchAdd(1, .monotonic);
        const sep: []const u8 = if (std.mem.eql(u8, dir_path, "/")) "" else "/";
        const candidate = std.fmt.bufPrint(
            &tmp_buf,
            "{s}{s}.{s}.md-pdf.{d}.{d}.tmp\x00",
            .{ dir_path, sep, base_name, pid, seq },
        ) catch std.fmt.bufPrint(
            &tmp_buf,
            "{s}{s}.md-pdf.{d}.{d}.tmp\x00",
            .{ dir_path, sep, pid, seq },
        ) catch {
            setErr(&out, "Target directory path is too long");
            return out;
        };
        tmp_path_z = candidate[0 .. candidate.len - 1 :0];
        switch (openTempExclusive(tmp_path_z.ptr, preserve_mode)) {
            .fd => |fd| {
                tmp_fd = fd;
                break;
            },
            .err => |e| {
                if (e != @intFromEnum(linux.E.EXIST)) {
                    out.error_len = errnoText(e, &out.error_buf).len;
                    return out;
                }
            },
        }
    }

    if (tmp_fd < 0) {
        setErr(&out, "Failed to create temporary file in target directory");
        return out;
    }

    var keep_tmp = false;
    defer {
        if (!keep_tmp) {
            _ = unlink(tmp_path_z.ptr);
        }
    }

    _ = fchmod(tmp_fd, preserve_mode);

    writeAllFd(tmp_fd, bytes) catch {
        const e: c_int = @intFromEnum(std.c.errno(-1));
        _ = std.c.close(tmp_fd);
        out.error_len = errnoText(e, &out.error_buf).len;
        return out;
    };

    if (fsync(tmp_fd) != 0) {
        const e: c_int = @intFromEnum(std.c.errno(-1));
        _ = std.c.close(tmp_fd);
        out.error_len = errnoText(e, &out.error_buf).len;
        return out;
    }

    if (std.c.close(tmp_fd) != 0) {
        const e: c_int = @intFromEnum(std.c.errno(-1));
        out.error_len = errnoText(e, &out.error_buf).len;
        return out;
    }

    if (rename(tmp_path_z.ptr, target_z.ptr) != 0) {
        const e: c_int = @intFromEnum(std.c.errno(-1));
        out.error_len = errnoText(e, &out.error_buf).len;
        return out;
    }
    keep_tmp = true;

    fsyncParentDir(dir_path);

    switch (statPathZ(target_z.ptr)) {
        .ok => |info| {
            out.ok = true;
            out.size = info.size;
            out.mtime_ms = info.mtimeMs();
            out.mode = info.mode;
            out.etag_len = info.formatEtag(&out.etag_buf).len;
        },
        else => {
            out.ok = true;
            out.size = bytes.len;
            out.mtime_ms = expected_mtime_ms;
            out.mode = @intCast(preserve_mode);
        },
    }
    return out;
}

fn saveFile(arena: *aerogel.Arena, input: *const SaveFileRequest, raw_in: []const u8) !SaveFileResult {
    const req_path = input.path.slice(raw_in);
    const bytes = input.data.slice(raw_in);
    const res = atomicSaveFile(
        req_path,
        bytes,
        input.expected_mtime_ms,
        input.expected_size,
        input.force,
        input.create_new,
    );

    var tok_buf: [aerogel.AG_FILE_TOKEN_LEN]u8 = undefined;
    var tok_slice: []const u8 = "";
    if (res.ok) {
        var path_buf: [PATH_MAX]u8 = undefined;
        if (toZ(&path_buf, req_path)) |pz| {
            if (aerogel.ag_file_grant(pz.ptr, aerogel.AG_FILE_READ | aerogel.AG_FILE_WRITE, &tok_buf)) {
                tok_slice = &tok_buf;
            }
        } else |_| {}
    }

    return .{
        .ok = res.ok,
        .conflict = res.conflict,
        .path = try arena.string(req_path),
        .token = try arena.string(tok_slice),
        .etag = try arena.string(res.etagStr()),
        .size = res.size,
        .mtime_ms = res.mtime_ms,
        .mode = res.mode,
        .current_size = res.current_size,
        .current_mtime_ms = res.current_mtime_ms,
        .error_msg = try arena.string(res.errMsg()),
    };
}

// ---------------------------------------------------------------------------
// Aerogel C ABI exports
// ---------------------------------------------------------------------------

const _aerogel_exports = aerogel.exportLibrary(.{
    .functions = .{
        aerogel.fnDef("open_file", openFile),
        aerogel.fnDef("revoke_file", revokeFile),
        aerogel.fnDef("save_file", saveFile),
        aerogel.fnDef("stat_file", statFile),
    },
});
comptime {
    _ = _aerogel_exports;
}

// ---------------------------------------------------------------------------
// Unit tests
// ---------------------------------------------------------------------------

test "atomic save preserves permissions and detects external modification" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir_abs = try tmp.dir.realPathFileAlloc(io, ".", alloc);
    defer alloc.free(dir_abs);

    const file_path = try std.fs.path.join(alloc, &.{ dir_abs, "doc.pdf" });
    defer alloc.free(file_path);

    const r1 = atomicSaveFile(file_path, "%PDF-1.4\nhello\n", 0, 0, true, false);
    try std.testing.expect(r1.ok);
    try std.testing.expect(!r1.conflict);

    var path_buf: [PATH_MAX]u8 = undefined;
    const pz = try toZ(&path_buf, file_path);
    try std.testing.expectEqual(@as(c_int, 0), chmod(pz.ptr, 0o640));

    const st1 = statPathZ(pz.ptr).ok;
    try std.testing.expectEqual(@as(u32, 0o640), st1.mode);

    const r2 = atomicSaveFile(file_path, "%PDF-1.4\nupdated!\n", st1.mtimeMs(), st1.size, false, false);
    try std.testing.expect(r2.ok);
    try std.testing.expectEqual(@as(u32, 0o640), r2.mode);
    try std.testing.expectEqual(@as(u64, 18), r2.size);

    const r3 = atomicSaveFile(file_path, "should not write", st1.mtimeMs(), st1.size, false, false);
    try std.testing.expect(!r3.ok);
    try std.testing.expect(r3.conflict);

    const content = try std.Io.Dir.cwd().readFileAlloc(io, file_path, alloc, .limited(1024));
    defer alloc.free(content);
    try std.testing.expectEqualStrings("%PDF-1.4\nupdated!\n", content);

    const r4 = atomicSaveFile(file_path, "nope", 0, 0, false, true);
    try std.testing.expect(!r4.ok);
    try std.testing.expect(r4.conflict);

    const r5 = atomicSaveFile(file_path, "forced", 0, 0, true, true);
    try std.testing.expect(r5.ok);
    try std.testing.expectEqual(@as(u32, 0o640), r5.mode);
}
