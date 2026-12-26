//! Read existing freedesktop thumbnail PNGs. Never run thumbnail generators.
const std = @import("std");
const Allocator = std.mem.Allocator;
const icons = @import("aerogel").utils.icons;
const max_thumb_bytes = 256 * 1024;
const thumb_subdirs = [_][]const u8{ "normal", "large", "x-large", "xx-large" };

/// Encodes an absolute POSIX path as a Freedesktop `file://` URI (UTF-8 percent-encoding
/// everything except RFC 3986 unreserved characters and `/`).
pub fn formatFileUri(allocator: Allocator, path: []const u8) ![]u8 {
    const hex = "0123456789ABCDEF";
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.appendSlice(allocator, "file://");
    for (path) |b| {
        const safe = std.ascii.isAlphanumeric(b) or b == '-' or b == '.' or b == '_' or b == '~' or b == '/';
        if (safe) {
            try out.append(allocator, b);
        } else {
            try out.appendSlice(allocator, &.{ '%', hex[b >> 4], hex[b & 0x0f] });
        }
    }
    return out.toOwnedSlice(allocator);
}

/// Returns lowercase 32-char hex MD5 of the Freedesktop `file://` URI for `path`.
pub fn thumbnailKey(allocator: Allocator, path: []const u8) ![32]u8 {
    const uri = try formatFileUri(allocator, path);
    defer allocator.free(uri);
    var digest: [16]u8 = undefined;
    std.crypto.hash.Md5.hash(uri, &digest, .{});
    return std.fmt.bytesToHex(digest, .lower);
}

pub fn lookup(arena: Allocator, io: std.Io, cache_dir: []const u8, path: []const u8, mtime: i96) ?[]u8 {
    const key = thumbnailKey(arena, path) catch return null;
    for (thumb_subdirs) |sub| {
        const filename = std.fmt.allocPrintSentinel(arena, "{s}/{s}/{s}.png", .{ cache_dir, sub, key }, 0) catch continue;
        const fd = std.c.open(filename.ptr, .{ .ACCMODE = .RDONLY, .NONBLOCK = true, .NOFOLLOW = true, .CLOEXEC = true }, @as(std.c.mode_t, 0));
        if (fd < 0) continue;
        const file: std.Io.File = .{ .handle = fd, .flags = .{ .nonblocking = true } };
        defer file.close(io);
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        const len = file.realPath(io, &buf) catch continue;
        if (!std.mem.eql(u8, buf[0..len], filename)) continue;
        const st = file.stat(io) catch continue;
        if (st.kind != .file or st.size < 8 or st.size > max_thumb_bytes or st.mtime.nanoseconds + std.time.ns_per_s < mtime) continue;
        const bytes = arena.alloc(u8, @intCast(st.size)) catch return null;
        if ((file.readPositionalAll(io, bytes, 0) catch continue) != bytes.len or !std.mem.startsWith(u8, bytes, "\x89PNG\r\n\x1a\n")) continue;
        return icons.encodeDataUrl(arena, "image/png", bytes) catch null;
    }
    return null;
}
