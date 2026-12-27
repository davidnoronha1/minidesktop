//! Off-screen rendering only. Does not open Wayland or start a PAM worker.
const std = @import("std");
const draw = @import("draw.zig");
extern fn cairo_image_surface_create_for_data([*]u8, c_int, c_int, c_int, c_int) *anyopaque;
extern fn cairo_surface_write_to_png(*anyopaque, [*:0]const u8) c_int;
extern fn cairo_surface_destroy(*anyopaque) void;
fn sample(path: [*:0]const u8, w: u32, h: u32, status: draw.Status, caps: bool, dots: usize) !void {
    const pixels = try std.heap.page_allocator.alloc(u8, w * h * 4);
    defer std.heap.page_allocator.free(pixels);
    draw.paint(pixels, w, h, status, caps, dots, 1);
    const surface = cairo_image_surface_create_for_data(pixels.ptr, 1, @intCast(w), @intCast(h), @intCast(w * 4));
    defer cairo_surface_destroy(surface);
    if (cairo_surface_write_to_png(surface, path) != 0) return error.WritePreview;
}
pub fn main() !void {
    try sample("dist/preview.png", 1280, 800, .idle, false, 0);
    try sample("dist/portrait.png", 440, 820, .typing, true, 8);
    try sample("dist/failed.png", 800, 540, .failed, false, 0);
}
