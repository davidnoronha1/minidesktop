//! A tray icon that comes as pixels over the bus.

const std = @import("std");
const Allocator = std.mem.Allocator;
const icons = @import("aerogel").utils.icons;
const dbus = @import("dbus");
const c = dbus.c;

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
