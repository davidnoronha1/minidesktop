//! Native module for md-wallpaper (runs inside aerogel's Landlock sandbox).
//! Responsibilities ONLY: directory listing (non-recursive or recursive, skipping
//! hidden files/dirs), image header metadata, and read-only file grants.

const std = @import("std");
const aerogel = @import("aerogel");
const imgmeta = @import("imgmeta.zig");

const MAX_IMAGES: usize = 2000;
const MAX_DEPTH: usize = 8;
const HEADER_BYTES: usize = 65536;

// The native SDK has no Io handle (it runs inside aerogel's Landlock sandbox),
// so file system calls use a process-wide single-threaded Io.
var threaded: std.Io.Threaded = .init_single_threaded;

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

fn statPath(io: std.Io, path: []const u8) ?StatResult {
    const st = std.Io.Dir.cwd().statFile(io, path, .{}) catch return null;
    return .{
        .size = st.size,
        .is_dir = st.kind == .directory,
        .is_reg = st.kind == .file,
    };
}

fn readHeaderMeta(io: std.Io, path: []const u8, ext_hint: []const u8) imgmeta.ImageMeta {
    const file = std.Io.Dir.cwd().openFile(io, path, .{ .follow_symlinks = false }) catch return .{};
    defer file.close(io);
    var buf: [HEADER_BYTES]u8 = undefined;
    const n = file.readPositionalAll(io, &buf, 0) catch return .{};
    return imgmeta.parseHeader(buf[0..n], ext_hint);
}

/// One image found by scanDir. All slices live in the scan arena.
const ScannedItem = struct {
    path: []const u8,
    rel_path: []const u8,
    name: []const u8,
    format: []const u8,
    width: u32,
    height: u32,
    size: u64,
    swaybg_ok: bool,
    token: [aerogel.AG_FILE_TOKEN_LEN]u8,
};

fn scanDir(
    alloc: std.mem.Allocator,
    io: std.Io,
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

    var dir = std.Io.Dir.cwd().openDir(io, cur_dir, .{ .iterate = true }) catch return;
    defer dir.close(io);
    var it = dir.iterate();
    while (true) {
        const ent = (it.next(io) catch break) orelse break;
        const name = ent.name;
        if (name.len == 0 or name[0] == '.') continue; // skip hidden files & . / ..

        if (out.items.len >= MAX_IMAGES) {
            truncated.* = true;
            return;
        }

        const sep: []const u8 = if (std.mem.eql(u8, cur_dir, "/")) "" else "/";
        const full_path = std.fmt.allocPrint(alloc, "{s}{s}{s}", .{ cur_dir, sep, name }) catch continue;

        // realpath resolves symlinks, so containment is checked on the real path.
        const real_path = std.Io.Dir.cwd().realPathFileAlloc(io, full_path, alloc) catch continue;
        if (!isInsideRoot(root_real, real_path)) continue;
        const st = statPath(io, real_path) orelse continue;

        const rel = (if (rel_prefix.len == 0)
            alloc.dupe(u8, name)
        else
            std.fmt.allocPrint(alloc, "{s}/{s}", .{ rel_prefix, name })) catch continue;

        if (st.is_dir) {
            if (recursive) {
                scanDir(alloc, io, root_real, real_path, rel, true, depth + 1, supported_csv, out, truncated);
            }
            continue;
        }
        if (!st.is_reg) continue;

        const ext = std.fs.path.extension(name);
        if (!imgmeta.isKnownImageExt(ext)) continue;

        const meta = readHeaderMeta(io, real_path, ext);
        const clean_ext = if (ext.len > 0 and ext[0] == '.') ext[1..] else ext;
        const swaybg_key = if (meta.swaybg_key.len > 0) meta.swaybg_key else clean_ext;
        const fmt_str = if (meta.format.len > 0) meta.format else clean_ext;
        const format = std.ascii.allocLowerString(alloc, fmt_str) catch continue;

        var tok: [aerogel.AG_FILE_TOKEN_LEN]u8 = undefined;
        if (!aerogel.ag_file_grant(real_path.ptr, aerogel.AG_FILE_READ, &tok)) continue;

        out.append(alloc, .{
            .path = real_path,
            .rel_path = rel,
            .name = std.fs.path.basename(rel),
            .format = format,
            .width = meta.width,
            .height = meta.height,
            .size = st.size,
            .swaybg_ok = imgmeta.isFormatSupported(supported_csv, swaybg_key),
            .token = tok,
        }) catch continue;
    }
}

// ---------------------------------------------------------------------------
// Exported native functions
// ---------------------------------------------------------------------------

fn failed(arena: *aerogel.Arena, dir: []const u8, msg: []const u8) !ListImagesResult {
    return .{
        .ok = false,
        .dir = try arena.string(dir),
        .truncated = false,
        .error_msg = try arena.string(msg),
        .images = .{},
    };
}

fn listImages(arena: *aerogel.Arena, input: *const ListImagesRequest, raw_in: []const u8) !ListImagesResult {
    const io = threaded.io();
    const req_dir = input.dir.slice(raw_in);
    const supported = input.supported_exts.slice(raw_in);

    var scratch_arena = std.heap.ArenaAllocator.init(aerogel.aerogel_allocator);
    defer scratch_arena.deinit();
    const scratch = scratch_arena.allocator();

    if (req_dir.len == 0 or std.mem.indexOfScalar(u8, req_dir, 0) != null) {
        return failed(arena, req_dir, "Invalid directory path");
    }
    const root_real = std.Io.Dir.cwd().realPathFileAlloc(io, req_dir, scratch) catch {
        return failed(arena, req_dir, "Directory not accessible");
    };
    const st = statPath(io, root_real) orelse return failed(arena, root_real, "Cannot stat directory");
    if (!st.is_dir) return failed(arena, root_real, "Path is not a directory");

    var scanned: std.ArrayList(ScannedItem) = .empty;
    var truncated = false;
    scanDir(scratch, io, root_real, root_real, "", input.recursive, 0, supported, &scanned, &truncated);

    std.mem.sort(ScannedItem, scanned.items, {}, struct {
        fn lessThan(_: void, a: ScannedItem, b: ScannedItem) bool {
            return std.ascii.lessThanIgnoreCase(a.rel_path, b.rel_path);
        }
    }.lessThan);

    // Build wire entries: allocate all strings BEFORE copyArray so Arena reallocs stay safe.
    const entries = try scratch.alloc(ImageEntry, scanned.items.len);
    for (scanned.items, entries) |it, *e| {
        e.* = .{
            .path = try arena.string(it.path),
            .rel_path = try arena.string(it.rel_path),
            .name = try arena.string(it.name),
            .token = try arena.string(&it.token),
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
