//! Cairo draws directly into the XRGB Wayland buffer. No password reaches here.
const std = @import("std");
const Image = opaque {};
const Pen = opaque {};
const Extents = extern struct { x: f64, y: f64, w: f64, h: f64, dx: f64, dy: f64 };
const Reader = *const fn (*[]const u8, [*]u8, c_uint) callconv(.c) c_int;
extern fn cairo_image_surface_create_from_png_stream(Reader, *[]const u8) *Image;
extern fn cairo_image_surface_create_for_data([*]u8, c_int, c_int, c_int, c_int) *Image;
extern fn cairo_surface_status(*Image) c_int;
extern fn cairo_surface_destroy(*Image) void;
extern fn cairo_surface_flush(*Image) void;
extern fn cairo_create(*Image) *Pen;
extern fn cairo_destroy(*Pen) void;
extern fn cairo_scale(*Pen, f64, f64) void;
extern fn cairo_translate(*Pen, f64, f64) void;
extern fn cairo_set_source_surface(*Pen, *Image, f64, f64) void;
extern fn cairo_set_source_rgba(*Pen, f64, f64, f64, f64) void;
extern fn cairo_paint(*Pen) void;
extern fn cairo_select_font_face(*Pen, [*:0]const u8, c_int, c_int) void;
extern fn cairo_set_font_size(*Pen, f64) void;
extern fn cairo_text_extents(*Pen, [*:0]const u8, *Extents) void;
extern fn cairo_move_to(*Pen, f64, f64) void;
extern fn cairo_show_text(*Pen, [*:0]const u8) void;
extern fn cairo_set_line_width(*Pen, f64) void;
extern fn cairo_set_line_cap(*Pen, c_int) void;
extern fn cairo_line_to(*Pen, f64, f64) void;
extern fn cairo_stroke(*Pen) void;
extern fn cairo_arc(*Pen, f64, f64, f64, f64, f64) void;
extern fn cairo_rectangle(*Pen, f64, f64, f64, f64) void;
extern fn cairo_fill(*Pen) void;
extern fn time(?*isize) isize;
extern fn localtime(*const isize) ?*const anyopaque;
extern fn strftime([*]u8, usize, [*:0]const u8, *const anyopaque) usize;

fn read(png: *[]const u8, dst: [*]u8, len: c_uint) callconv(.c) c_int {
    if (len > png.len) return 10;
    @memcpy(dst[0..len], png.*[0..len]);
    png.* = png.*[len..];
    return 0;
}

var background: ?*Image = null;
fn color(p: *Pen, rgb: u24, alpha: f64) void {
    cairo_set_source_rgba(p, @as(f64, @floatFromInt(rgb >> 16)) / 255, @as(f64, @floatFromInt((rgb >> 8) & 255)) / 255, @as(f64, @floatFromInt(rgb & 255)) / 255, alpha);
}

fn label(p: *Pen, y: f64, size: f64, text: [*:0]const u8) void {
    cairo_set_font_size(p, size);
    var ext: Extents = undefined;
    cairo_text_extents(p, text, &ext);
    cairo_move_to(p, -ext.x - ext.w / 2, y);
    cairo_show_text(p, text);
}

pub const Status = enum { idle, typing, checking, failed, overflow, unavailable };
pub fn paint(bytes: []u8, width: u32, height: u32, status: Status, caps: bool) void {
    const surface = cairo_image_surface_create_for_data(bytes.ptr, 1, @intCast(width), @intCast(height), @intCast(width * 4));
    defer cairo_surface_destroy(surface);
    const p = cairo_create(surface);
    defer cairo_destroy(p);
    const w: f64 = @floatFromInt(width);
    const h: f64 = @floatFromInt(height);
    cairo_translate(p, w / 2, h / 2);
    if (background == null) {
        var png: []const u8 = @embedFile("dist/night.png");
        background = cairo_image_surface_create_from_png_stream(read, &png);
    }
    const scale = @max(w / 2560, h / 1440);
    if (cairo_surface_status(background.?) == 0) {
        cairo_scale(p, scale, scale);
        cairo_set_source_surface(p, background.?, -1280, -720);
        cairo_paint(p);
        cairo_scale(p, 1 / scale, 1 / scale);
    } else {
        color(p, 0x181824, 1);
        cairo_paint(p);
    }

    const zoom = @min(1.35, w / 390, h / 690);
    cairo_scale(p, zoom, zoom);
    cairo_select_font_face(p, "Inter", 0, 0);
    color(p, 0xefeff7, 1);
    const now = time(null);
    if (localtime(&now)) |tm| {
        var buf: [80]u8 = undefined;
        if (strftime(&buf, buf.len, "%H:%M", tm) != 0) label(p, -38, 102, @ptrCast(&buf));
        if (strftime(&buf, buf.len, "%A, %B %-d", tm) != 0) label(p, 4, 21, @ptrCast(&buf));
    }

    const accent: u24 = switch (status) {
        .failed, .overflow, .unavailable => 0xffb4be,
        .checking => 0x94e2d5,
        else => 0xa4b5ff,
    };
    cairo_set_line_cap(p, 1);
    color(p, accent, 0.85);
    cairo_set_line_width(p, 58);
    cairo_move_to(p, -122, 103);
    cairo_line_to(p, 122, 103);
    cairo_stroke(p);
    color(p, 0x181824, 1);
    cairo_set_line_width(p, 55);
    cairo_move_to(p, -122, 103);
    cairo_line_to(p, 122, 103);
    cairo_stroke(p);
    color(p, accent, 1);
    cairo_set_line_width(p, 2);
    cairo_arc(p, -119, 101, 5, std.math.pi, 2 * std.math.pi);
    cairo_stroke(p);
    cairo_rectangle(p, -126, 101, 14, 11);
    cairo_stroke(p);
    label(p, 109, 17, switch (status) {
        .idle => "Password",
        .typing => "••••••",
        .checking => "Checking…",
        .failed => "Try again",
        .overflow => "Too long · Esc to clear",
        .unavailable => "No keyboard",
    });
    color(p, 0xefeff7, 1);
    label(p, 167, 15, if (caps) "Caps Lock is on" else "Press Enter to unlock");
    cairo_surface_flush(surface);
}
