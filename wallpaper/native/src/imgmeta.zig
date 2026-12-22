//! Pure-Zig image header parser: sniffs format magic bytes and extracts pixel
//! dimensions (applying EXIF orientation swap for JPEG/TIFF) from <= 64 KiB.

const std = @import("std");

pub const ImageMeta = struct {
    width: u32 = 0,
    height: u32 = 0,
    /// Detected canonical format name (lowercase, e.g. "png", "jpeg", "webp", "avif", "svg").
    /// Empty if unrecognized.
    format: []const u8 = "",
    /// Canonical extension to check against gdk-pixbuf loaders (e.g. "jpg", "webp").
    swaybg_key: []const u8 = "",
};

/// Known image extensions that md-wallpaper will include when scanning folders.
pub const KNOWN_IMAGE_EXTS = [_][]const u8{
    "png", "jpg", "jpeg", "jpe", "webp", "avif", "heic", "heif", "jxl",
    "gif", "bmp", "svg",  "svgz", "tif", "tiff", "ico",  "cur",  "tga",
    "targa", "pnm", "pbm", "pgm", "ppm", "xbm",  "xpm",  "icns", "qif",
    "qtif",  "ani",
};

pub fn isKnownImageExt(ext: []const u8) bool {
    const clean = if (ext.len > 0 and ext[0] == '.') ext[1..] else ext;
    if (clean.len == 0 or clean.len > 8) return false;
    var buf: [8]u8 = undefined;
    const lower = std.ascii.lowerString(buf[0..clean.len], clean);
    for (KNOWN_IMAGE_EXTS) |k| {
        if (std.mem.eql(u8, lower, k)) return true;
    }
    return false;
}

/// Checks if a swaybg key (from magic bytes or lowercase extension) is in the
/// comma-separated supported extensions list reported by the launcher.
pub fn isFormatSupported(supported_csv: []const u8, ext_or_key: []const u8) bool {
    if (ext_or_key.len == 0) return false;
    var it = std.mem.splitScalar(u8, supported_csv, ',');
    while (it.next()) |tok| {
        if (tok.len > 0 and std.ascii.eqlIgnoreCase(tok, ext_or_key)) return true;
    }
    return false;
}

pub fn parseHeader(buf: []const u8, ext_hint: []const u8) ImageMeta {
    if (buf.len >= 24 and std.mem.eql(u8, buf[0..8], "\x89PNG\r\n\x1a\n")) {
        return parsePng(buf);
    }
    if (buf.len >= 4 and buf[0] == 0xff and buf[1] == 0xd8 and buf[2] == 0xff) {
        return parseJpeg(buf);
    }
    if (buf.len >= 10 and (std.mem.eql(u8, buf[0..6], "GIF87a") or std.mem.eql(u8, buf[0..6], "GIF89a"))) {
        return .{
            .width = readU16Le(buf, 6),
            .height = readU16Le(buf, 8),
            .format = "gif",
            .swaybg_key = "gif",
        };
    }
    if (buf.len >= 12 and std.mem.eql(u8, buf[0..4], "RIFF") and std.mem.eql(u8, buf[8..12], "WEBP")) {
        return parseWebp(buf);
    }
    if (buf.len >= 12 and std.mem.eql(u8, buf[4..8], "ftyp")) {
        const brand = buf[8..12];
        if (std.mem.eql(u8, brand, "avif") or std.mem.eql(u8, brand, "avis")) {
            const dims = parseIsobmffIspe(buf);
            return .{ .width = dims.w, .height = dims.h, .format = "avif", .swaybg_key = "avif" };
        }
        if (std.mem.eql(u8, brand, "heic") or std.mem.eql(u8, brand, "heix") or
            std.mem.eql(u8, brand, "hevc") or std.mem.eql(u8, brand, "hevx") or
            std.mem.eql(u8, brand, "mif1") or std.mem.eql(u8, brand, "msf1"))
        {
            const dims = parseIsobmffIspe(buf);
            const fmt: []const u8 = if (hasBrand(buf, "avif")) "avif" else "heic";
            return .{ .width = dims.w, .height = dims.h, .format = fmt, .swaybg_key = fmt };
        }
    }
    if (buf.len >= 26 and buf[0] == 'B' and buf[1] == 'M') {
        return parseBmp(buf);
    }
    if (buf.len >= 8 and ((buf[0] == 'I' and buf[1] == 'I' and buf[2] == 0x2a and buf[3] == 0x00) or
        (buf[0] == 'M' and buf[1] == 'M' and buf[2] == 0x00 and buf[3] == 0x2a)))
    {
        return parseTiff(buf);
    }
    if (buf.len >= 12 and ((buf[0] == 0xff and buf[1] == 0x0a) or
        std.mem.eql(u8, buf[0..12], "\x00\x00\x00\x0cJXL \r\n\x87\n")))
    {
        return .{ .format = "jxl", .swaybg_key = "jxl" };
    }
    if (buf.len >= 6 and buf[0] == 0 and buf[1] == 0 and (buf[2] == 1 or buf[2] == 2) and buf[3] == 0) {
        return parseIco(buf);
    }
    if (buf.len >= 3 and buf[0] == 'P' and buf[1] >= '1' and buf[1] <= '6' and std.ascii.isWhitespace(buf[2])) {
        const dims = parsePnm(buf);
        return .{ .width = dims.w, .height = dims.h, .format = "pnm", .swaybg_key = "pnm" };
    }
    if (looksLikeSvg(buf)) {
        const dims = parseSvgDims(buf);
        return .{ .width = dims.w, .height = dims.h, .format = "svg", .swaybg_key = "svg" };
    }

    // Fallback to extension hint.
    const clean = if (ext_hint.len > 0 and ext_hint[0] == '.') ext_hint[1..] else ext_hint;
    if (std.ascii.eqlIgnoreCase(clean, "tga") or std.ascii.eqlIgnoreCase(clean, "targa")) {
        if (buf.len >= 18) {
            return .{
                .width = readU16Le(buf, 12),
                .height = readU16Le(buf, 14),
                .format = "tga",
                .swaybg_key = "tga",
            };
        }
        return .{ .format = "tga", .swaybg_key = "tga" };
    }
    if (std.ascii.eqlIgnoreCase(clean, "svgz")) return .{ .format = "svgz", .swaybg_key = "svgz" };
    if (std.ascii.eqlIgnoreCase(clean, "xbm")) return .{ .format = "xbm", .swaybg_key = "xbm" };
    if (std.ascii.eqlIgnoreCase(clean, "xpm")) return .{ .format = "xpm", .swaybg_key = "xpm" };
    if (std.ascii.eqlIgnoreCase(clean, "icns")) return .{ .format = "icns", .swaybg_key = "icns" };
    if (std.ascii.eqlIgnoreCase(clean, "ani")) return .{ .format = "ani", .swaybg_key = "ani" };
    if (std.ascii.eqlIgnoreCase(clean, "qif") or std.ascii.eqlIgnoreCase(clean, "qtif")) {
        return .{ .format = "qtif", .swaybg_key = "qtif" };
    }
    return .{};
}

fn readU16Le(b: []const u8, off: usize) u32 {
    return @as(u32, b[off]) | (@as(u32, b[off + 1]) << 8);
}

fn readU16Be(b: []const u8, off: usize) u32 {
    return (@as(u32, b[off]) << 8) | @as(u32, b[off + 1]);
}

fn readU24Le(b: []const u8, off: usize) u32 {
    return @as(u32, b[off]) | (@as(u32, b[off + 1]) << 8) | (@as(u32, b[off + 2]) << 16);
}

fn readU32Le(b: []const u8, off: usize) u32 {
    return @as(u32, b[off]) |
        (@as(u32, b[off + 1]) << 8) |
        (@as(u32, b[off + 2]) << 16) |
        (@as(u32, b[off + 3]) << 24);
}

fn readU32Be(b: []const u8, off: usize) u32 {
    return (@as(u32, b[off]) << 24) |
        (@as(u32, b[off + 1]) << 16) |
        (@as(u32, b[off + 2]) << 8) |
        @as(u32, b[off + 3]);
}

fn parsePng(buf: []const u8) ImageMeta {
    if (buf.len >= 24 and std.mem.eql(u8, buf[12..16], "IHDR")) {
        return .{
            .width = readU32Be(buf, 16),
            .height = readU32Be(buf, 20),
            .format = "png",
            .swaybg_key = "png",
        };
    }
    return .{ .format = "png", .swaybg_key = "png" };
}

fn parseJpeg(buf: []const u8) ImageMeta {
    var i: usize = 2;
    var w: u32 = 0;
    var h: u32 = 0;
    var orientation: u32 = 1;

    while (i + 3 < buf.len) {
        while (i < buf.len and buf[i] != 0xff) : (i += 1) {}
        while (i < buf.len and buf[i] == 0xff) : (i += 1) {}
        if (i >= buf.len) break;
        const marker = buf[i];
        i += 1;

        if (marker == 0xd9 or marker == 0xda) break; // EOI or SOS
        if (marker == 0xd8 or (marker >= 0xd0 and marker <= 0xd7) or marker == 0x01) continue;
        if (i + 2 > buf.len) break;
        const seg_len = readU16Be(buf, i);
        if (seg_len < 2 or i + seg_len > buf.len) break;

        if (marker == 0xe1 and seg_len >= 16 and std.mem.eql(u8, buf[i + 2 .. i + 8], "Exif\x00\x00")) {
            if (parseTiffOrientation(buf[i + 8 .. i + seg_len])) |o| {
                orientation = o;
            }
        }

        const is_sof = (marker >= 0xc0 and marker <= 0xc3) or
            (marker >= 0xc5 and marker <= 0xc7) or
            (marker >= 0xc9 and marker <= 0xcb) or
            (marker >= 0xcd and marker <= 0xcf);
        if (is_sof and seg_len >= 7) {
            h = readU16Be(buf, i + 3);
            w = readU16Be(buf, i + 5);
            break;
        }
        i += seg_len;
    }

    if (orientation >= 5 and orientation <= 8) {
        const tmp = w;
        w = h;
        h = tmp;
    }
    return .{ .width = w, .height = h, .format = "jpeg", .swaybg_key = "jpg" };
}

fn parseTiffOrientation(tiff: []const u8) ?u32 {
    if (tiff.len < 8) return null;
    const le = if (tiff[0] == 'I' and tiff[1] == 'I') true else if (tiff[0] == 'M' and tiff[1] == 'M') false else return null;
    const magic = if (le) readU16Le(tiff, 2) else readU16Be(tiff, 2);
    if (magic != 0x2a) return null;
    const ifd_off = if (le) readU32Le(tiff, 4) else readU32Be(tiff, 4);
    if (ifd_off + 2 > tiff.len) return null;
    const count = if (le) readU16Le(tiff, ifd_off) else readU16Be(tiff, ifd_off);
    var k: usize = 0;
    while (k < count) : (k += 1) {
        const off = ifd_off + 2 + k * 12;
        if (off + 12 > tiff.len) break;
        const tag = if (le) readU16Le(tiff, off) else readU16Be(tiff, off);
        if (tag == 0x0112) {
            return if (le) readU16Le(tiff, off + 8) else readU16Be(tiff, off + 8);
        }
    }
    return null;
}

fn parseBmp(buf: []const u8) ImageMeta {
    const dib_size = readU32Le(buf, 14);
    if (dib_size == 12 and buf.len >= 22) {
        return .{
            .width = readU16Le(buf, 18),
            .height = readU16Le(buf, 20),
            .format = "bmp",
            .swaybg_key = "bmp",
        };
    }
    const w_signed: i32 = @bitCast(readU32Le(buf, 18));
    const h_signed: i32 = @bitCast(readU32Le(buf, 22));
    return .{
        .width = @intCast(@abs(w_signed)),
        .height = @intCast(@abs(h_signed)),
        .format = "bmp",
        .swaybg_key = "bmp",
    };
}

fn parseWebp(buf: []const u8) ImageMeta {
    if (buf.len >= 30 and std.mem.eql(u8, buf[12..16], "VP8X")) {
        return .{
            .width = readU24Le(buf, 24) + 1,
            .height = readU24Le(buf, 27) + 1,
            .format = "webp",
            .swaybg_key = "webp",
        };
    }
    if (buf.len >= 25 and std.mem.eql(u8, buf[12..16], "VP8L") and buf[20] == 0x2f) {
        const b1: u32 = buf[21];
        const b2: u32 = buf[22];
        const b3: u32 = buf[23];
        const b4: u32 = buf[24];
        return .{
            .width = 1 + (((b2 & 0x3f) << 8) | b1),
            .height = 1 + (((b4 & 0x0f) << 10) | (b3 << 2) | ((b2 & 0xc0) >> 6)),
            .format = "webp",
            .swaybg_key = "webp",
        };
    }
    if (buf.len >= 30 and std.mem.eql(u8, buf[12..16], "VP8 ") and
        buf[23] == 0x9d and buf[24] == 0x01 and buf[25] == 0x2a)
    {
        return .{
            .width = readU16Le(buf, 26) & 0x3fff,
            .height = readU16Le(buf, 28) & 0x3fff,
            .format = "webp",
            .swaybg_key = "webp",
        };
    }
    return .{ .format = "webp", .swaybg_key = "webp" };
}

fn hasBrand(buf: []const u8, brand: []const u8) bool {
    if (buf.len < 16) return false;
    const ftyp_size = readU32Be(buf, 0);
    const limit = @min(buf.len, ftyp_size);
    var i: usize = 8;
    while (i + 4 <= limit) : (i += 4) {
        if (i == 12) continue; // minor_version
        if (std.mem.eql(u8, buf[i .. i + 4], brand)) return true;
    }
    return false;
}

const Dims = struct { w: u32 = 0, h: u32 = 0 };

fn parseIsobmffIspe(buf: []const u8) Dims {
    // Search for the `ispe` box (type 'ispe' followed by version/flags 4 bytes + width u32 BE + height u32 BE).
    // Take the largest ispe box (since thumbnails/aux items can appear before the primary item).
    var best: Dims = .{};
    var best_area: u64 = 0;
    var i: usize = 4;
    while (i + 16 <= buf.len) : (i += 1) {
        if (std.mem.eql(u8, buf[i .. i + 4], "ispe")) {
            const box_size = readU32Be(buf, i - 4);
            if (box_size == 20 and i + 16 <= buf.len) {
                const w = readU32Be(buf, i + 8);
                const h = readU32Be(buf, i + 12);
                const area: u64 = @as(u64, w) * @as(u64, h);
                if (w > 0 and h > 0 and w < 65536 and h < 65536 and area > best_area) {
                    best = .{ .w = w, .h = h };
                    best_area = area;
                }
            }
        }
    }
    return best;
}

fn parseTiff(buf: []const u8) ImageMeta {
    const le = buf[0] == 'I';
    const ifd_off = if (le) readU32Le(buf, 4) else readU32Be(buf, 4);
    if (ifd_off + 2 > buf.len) return .{ .format = "tiff", .swaybg_key = "tiff" };
    const count = if (le) readU16Le(buf, ifd_off) else readU16Be(buf, ifd_off);
    var w: u32 = 0;
    var h: u32 = 0;
    var orientation: u32 = 1;

    var k: usize = 0;
    while (k < count) : (k += 1) {
        const off = ifd_off + 2 + k * 12;
        if (off + 12 > buf.len) break;
        const tag = if (le) readU16Le(buf, off) else readU16Be(buf, off);
        const typ = if (le) readU16Le(buf, off + 2) else readU16Be(buf, off + 2);
        const val = if (typ == 3)
            (if (le) readU16Le(buf, off + 8) else readU16Be(buf, off + 8))
        else
            (if (le) readU32Le(buf, off + 8) else readU32Be(buf, off + 8));
        if (tag == 256) w = val;
        if (tag == 257) h = val;
        if (tag == 274) orientation = val;
    }
    if (orientation >= 5 and orientation <= 8) {
        const tmp = w;
        w = h;
        h = tmp;
    }
    return .{ .width = w, .height = h, .format = "tiff", .swaybg_key = "tiff" };
}

fn parseIco(buf: []const u8) ImageMeta {
    const count = readU16Le(buf, 4);
    var best_w: u32 = 0;
    var best_h: u32 = 0;
    var i: usize = 0;
    while (i < count and 6 + (i + 1) * 16 <= buf.len) : (i += 1) {
        const e = 6 + i * 16;
        const w: u32 = if (buf[e] == 0) 256 else buf[e];
        const h: u32 = if (buf[e + 1] == 0) 256 else buf[e + 1];
        if (@as(u64, w) * h > @as(u64, best_w) * best_h) {
            best_w = w;
            best_h = h;
        }
    }
    return .{ .width = best_w, .height = best_h, .format = "ico", .swaybg_key = "ico" };
}

fn parsePnm(buf: []const u8) Dims {
    var i: usize = 2;
    var nums: [2]u32 = .{ 0, 0 };
    var found: usize = 0;
    while (i < buf.len and found < 2) {
        while (i < buf.len) {
            if (std.ascii.isWhitespace(buf[i])) {
                i += 1;
            } else if (buf[i] == '#') {
                while (i < buf.len and buf[i] != '\n') : (i += 1) {}
            } else break;
        }
        const start = i;
        while (i < buf.len and std.ascii.isDigit(buf[i])) : (i += 1) {}
        if (i == start) break;
        nums[found] = std.fmt.parseInt(u32, buf[start..i], 10) catch 0;
        found += 1;
    }
    return .{ .w = nums[0], .h = nums[1] };
}

fn indexOfIgnoreCasePos(haystack: []const u8, start_index: usize, needle: []const u8) ?usize {
    if (needle.len == 0) return start_index;
    if (haystack.len < needle.len or start_index > haystack.len - needle.len) return null;
    var i: usize = start_index;
    while (i <= haystack.len - needle.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[i .. i + needle.len], needle)) return i;
    }
    return null;
}

fn looksLikeSvg(buf: []const u8) bool {
    const sample = buf[0..@min(buf.len, 1024)];
    const trimmed = std.mem.trimStart(u8, sample, " \t\r\n\xef\xbb\xbf");
    if (trimmed.len < 4 or trimmed[0] != '<') return false;
    return indexOfIgnoreCasePos(sample, 0, "<svg") != null;
}

fn parseSvgDims(buf: []const u8) Dims {
    const sample = buf[0..@min(buf.len, 4096)];
    const svg_start = indexOfIgnoreCasePos(sample, 0, "<svg") orelse return .{};
    const rest = sample[svg_start..];
    const tag_end = std.mem.indexOfScalar(u8, rest, '>') orelse rest.len;
    const tag = rest[0..tag_end];

    const w = parseSvgAttrNum(tag, "width");
    const h = parseSvgAttrNum(tag, "height");
    if (w > 0 and h > 0) return .{ .w = w, .h = h };

    if (indexOfIgnoreCasePos(tag, 0, "viewBox")) |vb_idx| {
        const after = tag[vb_idx + 7 ..];
        const q = std.mem.indexOfAny(u8, after, "\"'") orelse return .{ .w = w, .h = h };
        const qch = after[q];
        const inner = after[q + 1 ..];
        const end = std.mem.indexOfScalar(u8, inner, qch) orelse inner.len;
        var it = std.mem.tokenizeAny(u8, inner[0..end], " ,\t\r\n");
        _ = it.next();
        _ = it.next();
        const vw = if (it.next()) |s| parseRoundedPos(s) else 0;
        const vh = if (it.next()) |s| parseRoundedPos(s) else 0;
        return .{ .w = if (w > 0) w else vw, .h = if (h > 0) h else vh };
    }
    return .{ .w = w, .h = h };
}

fn parseSvgAttrNum(tag: []const u8, attr: []const u8) u32 {
    var pos: usize = 0;
    while (indexOfIgnoreCasePos(tag, pos, attr)) |idx| {
        const before_ok = idx == 0 or std.ascii.isWhitespace(tag[idx - 1]);
        const after_idx = idx + attr.len;
        if (before_ok and after_idx < tag.len) {
            var p = after_idx;
            while (p < tag.len and std.ascii.isWhitespace(tag[p])) : (p += 1) {}
            if (p < tag.len and tag[p] == '=') {
                p += 1;
                while (p < tag.len and std.ascii.isWhitespace(tag[p])) : (p += 1) {}
                if (p < tag.len and (tag[p] == '"' or tag[p] == '\'')) {
                    const q = tag[p];
                    p += 1;
                    const end = std.mem.indexOfScalarPos(u8, tag, p, q) orelse tag.len;
                    const val = tag[p..end];
                    // Reject percentage units since they aren't pixel dimensions.
                    if (std.mem.indexOfScalar(u8, val, '%') != null) return 0;
                    return parseRoundedPos(val);
                }
            }
        }
        pos = idx + 1;
    }
    return 0;
}

fn parseRoundedPos(s: []const u8) u32 {
    const t = std.mem.trim(u8, s, " \t\r\n");
    var end: usize = 0;
    while (end < t.len and (std.ascii.isDigit(t[end]) or t[end] == '.')) : (end += 1) {}
    if (end == 0) return 0;
    const f = std.fmt.parseFloat(f64, t[0..end]) catch return 0;
    if (f <= 0 or !std.math.isFinite(f)) return 0;
    return @intFromFloat(@round(f));
}

// ---------------------------------------------------------------------------
// Unit tests
// ---------------------------------------------------------------------------

test "parse PNG header" {
    const png = [_]u8{
        0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n',
        0x00, 0x00, 0x00, 0x0d, 'I', 'H', 'D', 'R',
        0x00, 0x00, 0x07, 0x80, // 1920
        0x00, 0x00, 0x04, 0x38, // 1080
        0x08, 0x02, 0x00, 0x00, 0x00,
    };
    const m = parseHeader(&png, "png");
    try std.testing.expectEqual(@as(u32, 1920), m.width);
    try std.testing.expectEqual(@as(u32, 1080), m.height);
    try std.testing.expectEqualStrings("png", m.format);
    try std.testing.expectEqualStrings("png", m.swaybg_key);
}

test "parse JPEG header with EXIF orientation swap" {
    const jpeg = [_]u8{
        0xff, 0xd8,
        // APP1 Exif, length = 30 (0x001e): "Exif\0\0" (6) + TIFF header (8) + IFD count(2)+entry(12) = 28 + 2 = 30
        0xff, 0xe1, 0x00, 0x1e,
        'E',  'x',  'i',  'f',  0x00, 0x00,
        'I',  'I',  0x2a, 0x00, 0x08, 0x00, 0x00, 0x00,
        0x01, 0x00,
        0x12, 0x01, 0x03, 0x00, 0x01, 0x00, 0x00, 0x00, 0x06, 0x00, 0x00, 0x00, // Orientation = 6 (90 CW)
        // SOF0: length 11, precision 8, height=600 (0x0258), width=800 (0x0320)
        0xff, 0xc0, 0x00, 0x0b, 0x08, 0x02, 0x58, 0x03, 0x20, 0x01, 0x01, 0x11, 0x00,
    };
    const m = parseHeader(&jpeg, "jpg");
    // Swapped by orientation 6
    try std.testing.expectEqual(@as(u32, 600), m.width);
    try std.testing.expectEqual(@as(u32, 800), m.height);
    try std.testing.expectEqualStrings("jpeg", m.format);
}

test "parse GIF and WebP VP8L headers" {
    const gif = "GIF89a\x40\x01\xf0\x00\x00\x00\x00";
    const mg = parseHeader(gif, "gif");
    try std.testing.expectEqual(@as(u32, 320), mg.width);
    try std.testing.expectEqual(@as(u32, 240), mg.height);
    try std.testing.expectEqualStrings("gif", mg.format);

    // WebP VP8L 640x480: (639 = 0x27f), (479 = 0x1df)
    // b1 = 0x7f, b2 = 0x02 | ((0x1df & 0x3) << 6) = 0xc2
    // b3 = (0x1df >> 2) & 0xff = 0x77, b4 = (0x1df >> 10) & 0xf = 0x00
    const webp = [_]u8{
        'R', 'I', 'F', 'F', 0x00, 0x00, 0x00, 0x00,
        'W', 'E', 'B', 'P', 'V',  'P',  '8',  'L',
        0x05, 0x00, 0x00, 0x00, 0x2f, 0x7f, 0xc2, 0x77, 0x00,
    };
    const mw = parseHeader(&webp, "jpg"); // intentionally wrong extension
    try std.testing.expectEqual(@as(u32, 640), mw.width);
    try std.testing.expectEqual(@as(u32, 480), mw.height);
    try std.testing.expectEqualStrings("webp", mw.format);
    try std.testing.expectEqualStrings("webp", mw.swaybg_key);
}

test "parse SVG viewBox and explicit dims" {
    const svg1 = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"1920px\" height=\"1080px\"></svg>";
    const m1 = parseHeader(svg1, "svg");
    try std.testing.expectEqual(@as(u32, 1920), m1.width);
    try std.testing.expectEqual(@as(u32, 1080), m1.height);
    try std.testing.expectEqualStrings("svg", m1.format);

    const svg2 = "<?xml version=\"1.0\"?><svg viewBox=\"0 0 800 600\"><rect/></svg>";
    const m2 = parseHeader(svg2, "svg");
    try std.testing.expectEqual(@as(u32, 800), m2.width);
    try std.testing.expectEqual(@as(u32, 600), m2.height);
}
