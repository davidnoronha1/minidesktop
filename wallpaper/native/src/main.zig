//! Native module for md-wallpaper (runs inside aerogel's Landlock sandbox).
//! Responsibilities ONLY: directory listing (non-recursive or recursive, skipping
//! hidden files/dirs), image header metadata, and read-only file grants.

const std = @import("std");
const aerogel = @import("aerogel");
const imgmeta = @import("imgmeta.zig");
const linux = std.os.linux;

const PATH_MAX: usize = 4096;
const MAX_IMAGES: usize = 2000;
const MAX_DEPTH: usize = 8;

extern "c" fn realpath(path: [*:0]const u8, resolved_path: [*]u8) ?[*:0]u8;
extern "c" fn opendir(name: [*:0]const u8) ?*std.c.DIR;
extern "c" fn readdir(dirp: *std.c.DIR) ?*std.c.dirent;
extern "c" fn closedir(dirp: *std.c.DIR) c_int;

// ---------------------------------------------------------------------------
// Wire schemas
// ---------------------------------------------------------------------------

pub const ListImagesRequest = extern struct {
    dir: aerogel.String,
    recursive: bool,
    supported_exts: aerogel.String,
};

pub const ImageEntry = extern struct {
    path: aerogel.String,
    rel_path: aerogel.String,
    name: aerogel.String,
    token: aerogel.String,
    format: aerogel.String,
    width: u32,
    height: u32,
    size: u64,
    swaybg_ok: bool,
};

pub const ListImagesResult = extern struct {
    ok: bool,
    dir: aerogel.String,
    truncated: bool,
    error_msg: aerogel.String,
    images: aerogel.Array(ImageEntry),
};

pub const RevokeTokensRequest = extern struct {
    tokens: aerogel.Array(aerogel.String),
};

pub const RevokeTokensResult = extern struct {
    revoked: u32,
};

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

fn toZ(buf: *[PATH_MAX]u8, s: []const u8) ![:0]const u8 {
    if (s.len == 0) return error.EmptyPath;
    if (s.len >= buf.len) return error.NameTooLong;
    if (std.mem.indexOfScalar(u8, s, 0) != null) return error.InvalidPath;
    @memcpy(buf[0..s.len], s);
    buf[s.len] = 0;
    return buf[0..s.len :0];
}

fn isInsideRoot(root: []const u8, candidate: []const u8) bool {
    if (std.mem.eql(u8, root, "/")) return candidate.len > 0 and candidate[0] == '/';
    if (!std.mem.startsWith(u8, candidate, root)) return false;
    return candidate.len == root.len or candidate[root.len] == '/';
}

const StatResult = struct {
    size: u64,
    is_dir: bool,
    is_reg: bool,
};

fn statPathZ(path_z: [*:0]const u8) ?StatResult {
    var st: linux.Statx = undefined;
    const mask = linux.STATX{ .TYPE = true, .SIZE = true };
    const rc = linux.statx(linux.AT.FDCWD, path_z, 0, mask, &st);
    if (linux.errno(rc) != .SUCCESS) return null;
    const mode: u32 = @intCast(st.mode);
    return .{
        .size = st.size,
        .is_dir = linux.S.ISDIR(mode),
        .is_reg = linux.S.ISREG(mode),
    };
}

fn readHeaderMeta(path_z: [*:0]const u8, ext_hint: []const u8) imgmeta.ImageMeta {
    const rc = linux.openat(
        linux.AT.FDCWD,
        path_z,
        .{ .ACCMODE = .RDONLY, .NOFOLLOW = true, .CLOEXEC = true },
        0,
    );
    if (linux.errno(rc) != .SUCCESS) return .{};
    const fd: c_int = @intCast(rc);
    defer _ = std.c.close(fd);

    var buf: [65536]u8 = undefined;
    var total: usize = 0;
    while (total < buf.len) {
        const n = std.c.read(fd, @as([*]u8, &buf) + total, buf.len - total);
        if (n < 0) {
            if (std.c.errno(n) == .INTR) continue;
            break;
        }
        if (n == 0) break;
        total += @intCast(n);
    }
    return imgmeta.parseHeader(buf[0..total], ext_hint);
}

const ScannedItem = struct {
    path: []u8,
    rel_path: []u8,
    name: []u8,
    format: []u8,
    width: u32,
    height: u32,
    size: u64,
    swaybg_ok: bool,
    token: [aerogel.AG_FILE_TOKEN_LEN]u8,
    has_token: bool,
};

fn scanDir(
    alloc: std.mem.Allocator,
    root_real: []const u8,
    cur_dir: []const u8,
    rel_prefix: []const u8,
    recursive: bool,
    depth: usize,
    supported_csv: []const u8,
    out: *std.ArrayList(ScannedItem),
    truncated: *bool,
) void {
    if (depth > MAX_DEPTH or out.items.len >= MAX_IMAGES) {
        if (out.items.len >= MAX_IMAGES) truncated.* = true;
        return;
    }

    var dir_z_buf: [PATH_MAX]u8 = undefined;
    const dir_z = toZ(&dir_z_buf, cur_dir) catch return;
    const dp = opendir(dir_z.ptr) orelse return;
    defer _ = closedir(dp);

    while (readdir(dp)) |ent| {
        const name_z: [*:0]const u8 = @ptrCast(&ent.name);
        const name = std.mem.span(name_z);
        if (name.len == 0 or name[0] == '.') continue; // skip hidden files & . / ..

        if (out.items.len >= MAX_IMAGES) {
            truncated.* = true;
            return;
        }

        const sep: []const u8 = if (std.mem.eql(u8, cur_dir, "/")) "" else "/";
        const full_path = std.fmt.allocPrint(alloc, "{s}{s}{s}", .{ cur_dir, sep, name }) catch continue;
        defer alloc.free(full_path);

        var full_z_buf: [PATH_MAX]u8 = undefined;
        const full_z = toZ(&full_z_buf, full_path) catch continue;

        const st = statPathZ(full_z.ptr) orelse continue;

        // Enforce root containment on symlinks too.
        var real_buf: [PATH_MAX]u8 = undefined;
        const real_p = realpath(full_z.ptr, &real_buf) orelse continue;
        const real_path = std.mem.span(real_p);
        if (!isInsideRoot(root_real, real_path)) continue;

        const rel = if (rel_prefix.len == 0)
            (alloc.dupe(u8, name) catch continue)
        else
            (std.fmt.allocPrint(alloc, "{s}/{s}", .{ rel_prefix, name }) catch continue);
        defer alloc.free(rel);

        if (st.is_dir) {
            if (recursive) {
                scanDir(alloc, root_real, real_path, rel, true, depth + 1, supported_csv, out, truncated);
            }
            continue;
        }
        if (!st.is_reg) continue;

        const ext = std.fs.path.extension(name);
        if (!imgmeta.isKnownImageExt(ext)) continue;

        var real_z_buf: [PATH_MAX]u8 = undefined;
        const real_z = toZ(&real_z_buf, real_path) catch continue;
        const meta = readHeaderMeta(real_z.ptr, ext);
        const clean_ext = if (ext.len > 0 and ext[0] == '.') ext[1..] else ext;
        const swaybg_key = if (meta.swaybg_key.len > 0) meta.swaybg_key else clean_ext;
        const swaybg_ok = imgmeta.isFormatSupported(supported_csv, swaybg_key);

        const fmt_str = if (meta.format.len > 0) meta.format else clean_ext;

        var tok: [aerogel.AG_FILE_TOKEN_LEN]u8 = undefined;
        const has_tok = aerogel.ag_file_grant(real_z.ptr, aerogel.AG_FILE_READ, &tok);
        if (!has_tok) continue;

        const item = ScannedItem{
            .path = alloc.dupe(u8, real_path) catch continue,
            .rel_path = alloc.dupe(u8, rel) catch {
                continue;
            },
            .name = alloc.dupe(u8, name) catch continue,
            .format = blk: {
                const f = alloc.alloc(u8, fmt_str.len) catch continue;
                _ = std.ascii.lowerString(f, fmt_str);
                break :blk f;
            },
            .width = meta.width,
            .height = meta.height,
            .size = st.size,
            .swaybg_ok = swaybg_ok,
            .token = tok,
            .has_token = has_tok,
        };
        out.append(alloc, item) catch continue;
    }
}

fn freeScanned(alloc: std.mem.Allocator, items: []ScannedItem) void {
    for (items) |it| {
        alloc.free(it.path);
        alloc.free(it.rel_path);
        alloc.free(it.name);
        alloc.free(it.format);
    }
}

// ---------------------------------------------------------------------------
// Exported native functions
// ---------------------------------------------------------------------------

fn listImages(arena: *aerogel.Arena, input: *const ListImagesRequest, raw_in: []const u8) !ListImagesResult {
    const req_dir = input.dir.slice(raw_in);
    const supported = input.supported_exts.slice(raw_in);

    var scratch_arena = std.heap.ArenaAllocator.init(aerogel.aerogel_allocator);
    defer scratch_arena.deinit();
    const scratch = scratch_arena.allocator();

    var dir_buf: [PATH_MAX]u8 = undefined;
    const dir_z = toZ(&dir_buf, req_dir) catch {
        return .{
            .ok = false,
            .dir = try arena.string(req_dir),
            .truncated = false,
            .error_msg = try arena.string("Invalid directory path"),
            .images = .{},
        };
    };

    var root_buf: [PATH_MAX]u8 = undefined;
    const root_p = realpath(dir_z.ptr, &root_buf) orelse {
        return .{
            .ok = false,
            .dir = try arena.string(req_dir),
            .truncated = false,
            .error_msg = try arena.string("Directory not accessible"),
            .images = .{},
        };
    };
    const root_real = std.mem.span(root_p);

    const st = statPathZ(root_p) orelse {
        return .{
            .ok = false,
            .dir = try arena.string(root_real),
            .truncated = false,
            .error_msg = try arena.string("Cannot stat directory"),
            .images = .{},
        };
    };
    if (!st.is_dir) {
        return .{
            .ok = false,
            .dir = try arena.string(root_real),
            .truncated = false,
            .error_msg = try arena.string("Path is not a directory"),
            .images = .{},
        };
    }

    var scanned: std.ArrayList(ScannedItem) = .empty;
    var truncated = false;
    scanDir(scratch, root_real, root_real, "", input.recursive, 0, supported, &scanned, &truncated);

    std.mem.sort(ScannedItem, scanned.items, {}, struct {
        fn lessThan(_: void, a: ScannedItem, b: ScannedItem) bool {
            return std.ascii.lessThanIgnoreCase(a.rel_path, b.rel_path);
        }
    }.lessThan);

    // Build wire entries: allocate all strings BEFORE copyArray so Arena reallocs stay safe.
    const entries = try scratch.alloc(ImageEntry, scanned.items.len);
    for (scanned.items, 0..) |it, idx| {
        entries[idx] = .{
            .path = try arena.string(it.path),
            .rel_path = try arena.string(it.rel_path),
            .name = try arena.string(it.name),
            .token = try arena.string(if (it.has_token) it.token[0..] else ""),
            .format = try arena.string(it.format),
            .width = it.width,
            .height = it.height,
            .size = it.size,
            .swaybg_ok = it.swaybg_ok,
        };
    }
    const dir_str = try arena.string(root_real);
    const err_str = try arena.string("");
    const arr = try arena.copyArray(ImageEntry, entries);

    return .{
        .ok = true,
        .dir = dir_str,
        .truncated = truncated,
        .error_msg = err_str,
        .images = arr,
    };
}

fn revokeTokens(arena: *aerogel.Arena, input: *const RevokeTokensRequest, raw_in: []const u8) !RevokeTokensResult {
    _ = arena;
    var count: u32 = 0;
    const toks = input.tokens.slice(raw_in);
    for (toks) |t_str| {
        const tok = t_str.slice(raw_in);
        if (tok.len != aerogel.AG_FILE_TOKEN_LEN) continue;
        var buf: [aerogel.AG_FILE_TOKEN_LEN + 1]u8 = undefined;
        @memcpy(buf[0..tok.len], tok);
        buf[tok.len] = 0;
        if (aerogel.ag_file_revoke(@ptrCast(&buf))) count += 1;
    }
    return .{ .revoked = count };
}

// ---------------------------------------------------------------------------
// Aerogel C ABI exports
// ---------------------------------------------------------------------------

const _aerogel_exports = aerogel.exportLibrary(.{
    .functions = .{
        aerogel.fnDef("list_images", listImages),
        aerogel.fnDef("revoke_tokens", revokeTokens),
    },
});
comptime {
    _ = _aerogel_exports;
}

// ---------------------------------------------------------------------------
// Unit tests
// ---------------------------------------------------------------------------

test "isInsideRoot rejects sibling prefix escapes" {
    try std.testing.expect(isInsideRoot("/home/user/pics", "/home/user/pics/a.png"));
    try std.testing.expect(isInsideRoot("/home/user/pics", "/home/user/pics/sub/b.jpg"));
    try std.testing.expect(!isInsideRoot("/home/user/pics", "/home/user/pics2/evil.png"));
    try std.testing.expect(!isInsideRoot("/home/user/pics", "/etc/passwd"));
}
