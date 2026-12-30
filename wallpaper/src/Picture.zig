//! An image as a binary PPM file (P6) has it: a line or two of text, then the plain pixels.

const std = @import("std");
const Picture = @This();

width: u32,
height: u32,
/// Three bytes each, row by row from the top left.
rgb: []const u8,

pub fn parse(bytes: []const u8) !Picture {
    if (!std.mem.startsWith(u8, bytes, "P6")) return error.NotPpm;
    var at: usize = 2;
    var numbers: [3]u32 = undefined;
    for (&numbers) |*number| {
        while (at < bytes.len and (std.ascii.isWhitespace(bytes[at]) or bytes[at] == '#')) {
            // A comment goes on until the end of its line.
            if (bytes[at] == '#') at = std.mem.findScalarPos(u8, bytes, at, '\n') orelse bytes.len else at += 1;
        }
        const start = at;
        while (at < bytes.len and std.ascii.isDigit(bytes[at])) at += 1;
        number.* = std.fmt.parseInt(u32, bytes[start..at], 10) catch return error.NotPpm;
    }
    const width, const height, const max = numbers;
    if (max != 255) return error.PpmNeeds8Bits;
    if (width == 0 or height == 0 or width > 32768 or height > 32768) return error.PpmSize;
    // One whitespace character after the last number.
    const size = @as(usize, width) * height * 3;
    if (bytes.len < at + 1 + size) return error.PpmTooShort;
    return .{ .width = width, .height = height, .rgb = bytes[at + 1 ..][0..size] };
}

pub fn format(picture: Picture, arena: std.mem.Allocator) ![]const u8 {
    return std.fmt.allocPrint(arena, "P6\n{d} {d}\n255\n{s}", .{ picture.width, picture.height, picture.rgb });
}
