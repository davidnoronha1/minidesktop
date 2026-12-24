const std = @import("std");
const dbus = @import("dbus");
const c = dbus.c;
const Pixmap = @import("../src/tray/icon.zig").Pixmap;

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
