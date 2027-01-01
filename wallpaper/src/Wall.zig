//! What to draw, with everything it needs. A `.wall` file is a .tar.gz with whichever of these it has:
//!   wall.json     the fields of Options.zig
//!   shader.frag   drawn instead of the preset, see Shader.zig
//!   image.ppm     drawn instead of the preset, or given to the shader

const std = @import("std");
const Options = @import("Options.zig");
const Picture = @import("Picture.zig");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const flate = std.compress.flate;
const Wall = @This();

options: Options = .{},
shader: ?[:0]const u8 = null,
image: ?Picture = null,

const life = @embedFile("life.frag");
/// Of one file, unpacked. A small .tar.gz can unpack to far more than there is memory.
const max_size = 512 << 20;

/// The shader to draw with, if it takes one.
pub fn source(wall: Wall) ?[:0]const u8 {
    if (wall.shader) |own| return own;
    return if (wall.image == null and wall.options.preset == .life) life else null;
}

/// The same for the same wallpaper.
pub fn hash(wall: Wall, arena: Allocator) !u64 {
    return hashWith(arena, wall.options, wall.source() orelse "", wall.imageHash());
}

/// The same without the image at hand.
pub fn hashWith(arena: Allocator, options: Options, drawn_with: []const u8, image_hash: u64) !u64 {
    var h: std.hash.Wyhash = .init(image_hash);
    h.update(try std.json.Stringify.valueAlloc(arena, options, .{}));
    h.update(drawn_with);
    return h.final();
}

pub fn imageHash(wall: Wall) u64 {
    const image = wall.image orelse return 0;
    var h: std.hash.Wyhash = .init(0);
    h.update(std.mem.asBytes(&[_]u32{ image.width, image.height }));
    h.update(image.rgb);
    return h.final();
}

pub fn read(arena: Allocator, io: Io, path: []const u8) !Wall {
    const file = try Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    var file_buffer: [16 * 1024]u8 = undefined;
    var reader = file.reader(io, &file_buffer);
    return unpack(arena, &reader.interface);
}

pub fn unpack(arena: Allocator, packed_file: *Io.Reader) !Wall {
    var window: [flate.max_window_len]u8 = undefined;
    var unzip: flate.Decompress = .init(packed_file, .gzip, &window);
    var name: [std.fs.max_path_bytes]u8 = undefined;
    var link: [std.fs.max_path_bytes]u8 = undefined;
    var files: std.tar.Iterator = .init(&unzip.reader, .{ .file_name_buffer = &name, .link_name_buffer = &link });

    var wall: Wall = .{};
    while (try files.next()) |file| {
        // `tar -C folder .` puts "./" in front.
        const is = std.meta.stringToEnum(enum { @"wall.json", @"shader.frag", @"image.ppm" }, std.mem.cutPrefix(u8, file.name, "./") orelse file.name) orelse continue;
        if (file.kind != .file) continue;
        if (file.size > max_size) return error.FileTooBig;
        const bytes = try arena.allocSentinel(u8, @intCast(file.size), 0);
        try unzip.reader.readSliceAll(bytes);
        files.unread_file_bytes = 0;
        switch (is) {
            .@"wall.json" => wall.options = try std.json.parseFromSliceLeaky(Options, arena, bytes, .{ .ignore_unknown_fields = true }),
            .@"shader.frag" => wall.shader = bytes,
            .@"image.ppm" => wall.image = try .parse(bytes),
        }
    }
    return wall;
}

/// Replaces `path` at once, so that nobody reads half of it.
pub fn write(wall: Wall, arena: Allocator, io: Io, path: []const u8) !void {
    const cwd = Io.Dir.cwd();
    const new = try std.fmt.allocPrint(arena, "{s}.new", .{path});
    {
        const file = try cwd.createFile(io, new, .{});
        defer file.close(io);
        var buffer: [16 * 1024]u8 = undefined;
        var writer = file.writer(io, &buffer);
        try wall.pack(arena, &writer.interface);
        try writer.interface.flush();
    }
    try cwd.rename(new, cwd, path, io);
}

/// `to` needs a buffer.
pub fn pack(wall: Wall, arena: Allocator, to: *Io.Writer) !void {
    const window = try arena.alloc(u8, flate.max_window_len);
    const zip = try arena.create(flate.Compress);
    zip.* = try .init(to, window, .gzip, .fastest);
    var files: std.tar.Writer = .{ .underlying_writer = &zip.writer };
    try files.writeFileBytes("wall.json", try std.json.Stringify.valueAlloc(arena, wall.options, .{ .whitespace = .indent_2 }), .{ .mode = 0o644 });
    if (wall.shader) |shader| try files.writeFileBytes("shader.frag", shader, .{ .mode = 0o644 });
    if (wall.image) |image| try files.writeFileBytes("image.ppm", try image.format(arena), .{ .mode = 0o644 });
    try files.finishPedantically();
    try zip.finish();
}
