//! A tray icon as a `data:` URL: from an icon theme by name, or from pixels sent over the bus.

const std = @import("std");
const Allocator = std.mem.Allocator;
const icons = @import("../icons.zig");
const dbus = @import("dbus.zig");
const c = dbus.c;

const max_file_bytes = 512 * 1024;

const sizes = [_][]const u8{
    "scalable", "36x36", "32x32", "48x48", "24x24", "22x22", "16x16", "64x64", "96x96", "128x128", "256x256",
};
const categories = [_][]const u8{
    "status", "apps", "panel", "devices", "actions", "categories", "emblems", "places", "mimetypes",
};
const themes = [_][]const u8{ "hicolor", "Papirus", "Adwaita" };

/// The icon called `name`, or in the file `name`. `theme_path` is the application's own icon
/// folder; it can be empty.
pub fn byName(allocator: Allocator, io: std.Io, name: []const u8, theme_path: []const u8) ?[]u8 {
    if (name.len == 0 or std.mem.indexOf(u8, name, "..") != null) return null;
    if (name[0] == '/') return icons.loadIconDataUrl(allocator, io, name, max_file_bytes);

    if (theme_path.len > 0) {
        if (icons.loadNamed(allocator, io, theme_path, name, max_file_bytes)) |url| return url;
        if (fromTheme(allocator, io, theme_path, name)) |url| return url;
        if (fromIconsFolder(allocator, io, theme_path, name)) |url| return url;
    }
    for ([_]struct { [*:0]const u8, []const u8 }{
        .{ "XDG_DATA_HOME", "/icons" },
        .{ "HOME", "/.local/share/icons" },
    }) |place| {
        const variable, const sub_path = place;
        const base = std.mem.span(std.c.getenv(variable) orelse continue);
        if (base.len == 0) continue;
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        const dir = std.fmt.bufPrint(&buf, "{s}{s}", .{ base, sub_path }) catch continue;
        if (fromIconsFolder(allocator, io, dir, name)) |url| return url;
    }
    return fromIconsFolder(allocator, io, "/usr/share/icons", name) orelse
        icons.loadNamed(allocator, io, "/usr/share/pixmaps", name, max_file_bytes);
}

fn fromIconsFolder(allocator: Allocator, io: std.Io, dir: []const u8, name: []const u8) ?[]u8 {
    for (themes) |theme| {
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        const theme_dir = std.fmt.bufPrint(&buf, "{s}/{s}", .{ dir, theme }) catch return null;
        if (fromTheme(allocator, io, theme_dir, name)) |url| return url;
    }
    return icons.loadNamed(allocator, io, dir, name, max_file_bytes);
}

fn fromTheme(allocator: Allocator, io: std.Io, theme_dir: []const u8, name: []const u8) ?[]u8 {
    for (sizes) |size| {
        for (categories) |category| {
            var buf: [std.fs.max_path_bytes]u8 = undefined;
            const dir = std.fmt.bufPrint(&buf, "{s}/{s}/{s}", .{ theme_dir, size, category }) catch return null;
            if (icons.loadNamed(allocator, io, dir, name, max_file_bytes)) |url| return url;
        }
    }
    return null;
}

/// An image as sent over the bus: big-endian ARGB32.
pub const Pixmap = struct {
    width: i32,
    height: i32,
    argb: []const u8,

    fn valid(self: Pixmap) bool {
        const max = 512;
        if (self.width <= 0 or self.height <= 0 or self.width > max or self.height > max) return false;
        return self.argb.len == @as(usize, @intCast(self.width * self.height)) * 4;
    }

    /// Whether its size is nearer the one wanted; of two as near, the larger one is better.
    fn betterThan(self: Pixmap, other: Pixmap) bool {
        const wanted = 36;
        const size = @max(self.width, self.height);
        const other_size = @max(other.width, other.height);
        const off = @abs(size - wanted);
        const other_off = @abs(other_size - wanted);
        return off < other_off or (off == other_off and size > other_size);
    }

    /// The best of an `a(iiay)`, borrowed from the message.
    pub fn best(iter: *dbus.Iter) ?Pixmap {
        var found: ?Pixmap = null;
        var list = iter.enter(c.DBUS_TYPE_ARRAY) orelse return null;
        while (list.enter(c.DBUS_TYPE_STRUCT)) |inside| : (list.next()) {
            var fields = inside;
            const width = fields.int() orelse continue;
            fields.next();
            const height = fields.int() orelse continue;
            fields.next();
            const pixmap: Pixmap = .{ .width = width, .height = height, .argb = fields.bytes() };
            if (pixmap.valid() and (found == null or pixmap.betterThan(found.?))) found = pixmap;
        }
        return found;
    }

    /// As a PNG that isn't compressed.
    pub fn dataUrl(self: Pixmap, allocator: Allocator) ![]u8 {
        // Scanlines: a filter byte (0: none), then RGBA. In one piece, because each write to
        // `stored` makes a block of its own.
        const row_len = @as(usize, @intCast(self.width)) * 4;
        var scanlines: std.ArrayList(u8) = .empty;
        defer scanlines.deinit(allocator);
        for (0..self.argb.len / 4) |i| {
            const pixel = self.argb[i * 4 ..][0..4];
            if (i * 4 % row_len == 0) try scanlines.append(allocator, 0);
            try scanlines.appendSlice(allocator, &.{ pixel[1], pixel[2], pixel[3], pixel[0] });
        }
        var zlib: std.Io.Writer.Allocating = .init(allocator);
        defer zlib.deinit();
        var stored = try std.compress.flate.Compress.Raw.init(&zlib.writer, &.{}, .zlib);
        try stored.writer.writeAll(scanlines.items);
        try stored.finish();

        var png: std.Io.Writer.Allocating = .init(allocator);
        defer png.deinit();
        try png.writer.writeAll("\x89PNG\r\n\x1a\n");
        var header: [13]u8 = undefined;
        std.mem.writeInt(i32, header[0..4], self.width, .big);
        std.mem.writeInt(i32, header[4..8], self.height, .big);
        // 8 bits per channel, RGBA, and the only methods there are.
        header[8..13].* = .{ 8, 6, 0, 0, 0 };
        try appendPngChunk(&png, "IHDR", &header);
        try appendPngChunk(&png, "IDAT", zlib.written());
        try appendPngChunk(&png, "IEND", &.{});
        return icons.encodeDataUrl(allocator, "image/png", png.written());
    }
};

fn appendPngChunk(png: *std.Io.Writer.Allocating, chunk_type: *const [4]u8, payload: []const u8) !void {
    try png.writer.writeInt(u32, @intCast(payload.len), .big);
    const crc_start = png.written().len;
    try png.writer.writeAll(chunk_type);
    try png.writer.writeAll(payload);
    const crc = std.hash.Crc32.hash(png.written()[crc_start..]);
    try png.writer.writeInt(u32, crc, .big);
}

test "Pixmap.best picks the valid size closest to 36px" {
    const pixels: [48 * 48 * 4]u8 = @splat(0);
    const msg = dbus.methodCall(.{ .dest = ":1.1", .path = "/a" }, "a.b", "C", .{}).?;
    defer c.dbus_message_unref(msg);
    var iter: c.DBusMessageIter = .{};
    var list: c.DBusMessageIter = .{};
    c.dbus_message_iter_init_append(msg, &iter);
    _ = c.dbus_message_iter_open_container(&iter, c.DBUS_TYPE_ARRAY, "(iiay)", &list);
    for ([_][2]i32{ .{ 16, 16 * 16 * 4 }, .{ 36, 10 }, .{ 32, 32 * 32 * 4 }, .{ 48, 48 * 48 * 4 } }) |image| {
        const size, const len = image;
        const ptr: [*]const u8 = &pixels;
        var fields: c.DBusMessageIter = .{};
        var bytes: c.DBusMessageIter = .{};
        _ = c.dbus_message_iter_open_container(&list, c.DBUS_TYPE_STRUCT, null, &fields);
        _ = c.dbus_message_iter_append_basic(&fields, c.DBUS_TYPE_INT32, &size);
        _ = c.dbus_message_iter_append_basic(&fields, c.DBUS_TYPE_INT32, &size);
        _ = c.dbus_message_iter_open_container(&fields, c.DBUS_TYPE_ARRAY, "y", &bytes);
        _ = c.dbus_message_iter_append_fixed_array(&bytes, c.DBUS_TYPE_BYTE, @ptrCast(&ptr), len);
        _ = c.dbus_message_iter_close_container(&fields, &bytes);
        _ = c.dbus_message_iter_close_container(&list, &fields);
    }
    _ = c.dbus_message_iter_close_container(&iter, &list);

    var args: dbus.Iter = .init(msg);
    try std.testing.expectEqual(32, Pixmap.best(&args).?.width);
}

test "Pixmap.dataUrl makes a valid PNG" {
    const alloc = std.testing.allocator;
    // 2x1 ARGB32 big-endian: opaque red, half-transparent green
    const argb = [_]u8{
        0xFF, 0xFF, 0x00, 0x00,
        0x80, 0x00, 0xFF, 0x00,
    };
    const url = try (Pixmap{ .width = 2, .height = 1, .argb = &argb }).dataUrl(alloc);
    defer alloc.free(url);

    const prefix = "data:image/png;base64,";
    try std.testing.expect(std.mem.startsWith(u8, url, prefix));

    const b64 = url[prefix.len..];
    const dec = std.base64.standard.Decoder;
    const out_len = try dec.calcSizeForSlice(b64);
    const png = try alloc.alloc(u8, out_len);
    defer alloc.free(png);
    try dec.decode(png, b64);

    // PNG signature
    try std.testing.expectEqualSlices(u8, &.{ 0x89, 'P', 'N', 'G', '\r', '\n', 0x1A, '\n' }, png[0..8]);
    // IHDR chunk length=13, type="IHDR", width=2, height=1, depth=8, color=6
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 13, 'I', 'H', 'D', 'R' }, png[8..16]);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 2, 0, 0, 0, 1, 8, 6, 0, 0, 0 }, png[16..29]);
    // The IDAT payload is a zlib stream of the filtered RGBA rows.
    const idat_len = std.mem.readInt(u32, png[33..37], .big);
    var compressed: std.Io.Reader = .fixed(png[41..][0..idat_len]);
    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var inflate: std.compress.flate.Decompress = .init(&compressed, .zlib, &window);
    var rows: [9]u8 = undefined;
    try inflate.reader.readSliceAll(&rows);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0xFF, 0, 0, 0xFF, 0, 0xFF, 0, 0x80 }, &rows);
    // IEND chunk at tail
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0, 'I', 'E', 'N', 'D', 0xAE, 0x42, 0x60, 0x82 }, png[png.len - 12 ..]);
}

test "byName finds a theme path's icon and rejects traversal" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(io, .{ .sub_path = "custom.svg", .data = "<svg/>" });
    const dir_path = try tmp.dir.realPathFileAlloc(io, ".", alloc);
    defer alloc.free(dir_path);

    const url = byName(alloc, io, "custom", dir_path).?;
    defer alloc.free(url);
    try std.testing.expect(std.mem.startsWith(u8, url, "data:image/svg+xml;base64,"));

    const file = try std.fmt.allocPrint(alloc, "{s}/custom.svg", .{dir_path});
    defer alloc.free(file);
    const file_url = byName(alloc, io, file, "").?;
    defer alloc.free(file_url);
    try std.testing.expectEqualStrings(url, file_url);

    try std.testing.expectEqual(null, byName(alloc, io, "../etc/passwd", dir_path));
}
