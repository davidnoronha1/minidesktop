//! Detects installed gdk-pixbuf image loaders so md-wallpaper can flag
//! formats Chromium previews but swaybg cannot load (e.g. WebP/AVIF/HEIC).

const std = @import("std");

const CACHE_CANDIDATES = [_][]const u8{
    "/usr/lib64/gdk-pixbuf-2.0/2.10.0/loaders.cache",
    "/usr/lib/gdk-pixbuf-2.0/2.10.0/loaders.cache",
    "/usr/lib/x86_64-linux-gnu/gdk-pixbuf-2.0/2.10.0/loaders.cache",
    "/usr/lib/aarch64-linux-gnu/gdk-pixbuf-2.0/2.10.0/loaders.cache",
};

/// Built-in gdk-pixbuf loaders linked directly into libgdk_pixbuf-2.0 on most distros
/// (confirmed via `ldd /usr/bin/swaybg` + `gdk_pixbuf_get_formats()`).
const BUILTIN_EXTS = [_][]const u8{ "png", "jpg", "jpeg", "jpe" };

/// Parses a gdk-pixbuf loaders.cache file, extracting extensions from the 4th
/// line of each loader block (quoted tokens terminated by "").
pub fn parseLoadersCache(alloc: std.mem.Allocator, content: []const u8) ![][]const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    errdefer list.deinit(alloc);

    for (BUILTIN_EXTS) |ext| {
        try appendUnique(alloc, &list, ext);
    }

    var lines = std.mem.splitScalar(u8, content, '\n');
    // Each non-empty, non-comment block in loaders.cache is:
    //   0: "<so path>"
    //   1: "<name>" <flags> "<domain>" "<desc>" "<license>"
    //   2: "<mime>" ... ""
    //   3: "<ext>" ... ""
    //   4+: signature lines
    var block_line: usize = 0;
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0) {
            block_line = 0;
            continue;
        }
        if (line[0] == '#') continue;

        if (block_line == 3) {
            var i: usize = 0;
            while (i < line.len) {
                while (i < line.len and line[i] != '"') : (i += 1) {}
                if (i >= line.len) break;
                i += 1; // skip opening quote
                const start = i;
                while (i < line.len and line[i] != '"') : (i += 1) {}
                const token = line[start..i];
                if (i < line.len) i += 1; // skip closing quote
                if (token.len > 0) {
                    const lower = try alloc.alloc(u8, token.len);
                    _ = std.ascii.lowerString(lower, token);
                    if (!contains(list.items, lower)) {
                        try list.append(alloc, lower);
                    } else {
                        alloc.free(lower);
                    }
                }
            }
        }
        block_line += 1;
    }

    return try list.toOwnedSlice(alloc);
}

fn contains(items: []const []const u8, needle: []const u8) bool {
    for (items) |it| {
        if (std.mem.eql(u8, it, needle)) return true;
    }
    return false;
}

fn appendUnique(alloc: std.mem.Allocator, list: *std.ArrayList([]const u8), ext: []const u8) !void {
    if (!contains(list.items, ext)) {
        try list.append(alloc, try alloc.dupe(u8, ext));
    }
}

/// Loads supported gdk-pixbuf extensions from the system loaders.cache.
/// Respects `GDK_PIXBUF_MODULE_FILE` if set.
pub fn detectSupportedExtensions(
    alloc: std.mem.Allocator,
    io: std.Io,
    env: *const std.process.Environ.Map,
) ![][]const u8 {
    if (env.get("GDK_PIXBUF_MODULE_FILE")) |custom| {
        if (custom.len > 0) {
            if (std.Io.Dir.cwd().readFileAlloc(io, custom, alloc, .limited(256 * 1024))) |data| {
                defer alloc.free(data);
                return try parseLoadersCache(alloc, data);
            } else |_| {}
        }
    }

    for (CACHE_CANDIDATES) |path| {
        if (std.Io.Dir.cwd().readFileAlloc(io, path, alloc, .limited(256 * 1024))) |data| {
            defer alloc.free(data);
            return try parseLoadersCache(alloc, data);
        } else |_| {}
    }

    // Fallback to built-ins if cache cannot be read.
    var list: std.ArrayList([]const u8) = .empty;
    for (BUILTIN_EXTS) |ext| {
        try appendUnique(alloc, &list, ext);
    }
    return try list.toOwnedSlice(alloc);
}

// ---------------------------------------------------------------------------
// Unit tests
// ---------------------------------------------------------------------------

test "parseLoadersCache extracts extensions and includes builtins" {
    const sample =
        \\# GdkPixbuf Image Loader Modules file
        \\"/usr/lib64/gdk-pixbuf-2.0/2.10.0/loaders/libpixbufloader-bmp.so"
        \\"bmp" 5 "gdk-pixbuf" "BMP" "LGPL"
        \\"image/bmp" "image/x-bmp" ""
        \\"bmp" ""
        \\"BM" "" 100
        \\
        \\"/usr/lib64/gdk-pixbuf-2.0/2.10.0/loaders/libpixbufloader-tiff.so"
        \\"tiff" 5 "gdk-pixbuf" "TIFF" "LGPL"
        \\"image/tiff" ""
        \\"tiff" "tif" ""
        \\"MM *" "  z " 100
        \\
    ;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const exts = try parseLoadersCache(arena_state.allocator(), sample);

    try std.testing.expect(contains(exts, "png"));
    try std.testing.expect(contains(exts, "jpg"));
    try std.testing.expect(contains(exts, "jpeg"));
    try std.testing.expect(contains(exts, "bmp"));
    try std.testing.expect(contains(exts, "tiff"));
    try std.testing.expect(contains(exts, "tif"));
    try std.testing.expect(!contains(exts, "webp"));
    try std.testing.expect(!contains(exts, "avif"));
}
