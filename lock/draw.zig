//! Cairo draws directly into the XRGB Wayland buffer. No password reaches here.
const std = @import("std");
const Image = opaque {};
const Pen = opaque {};
const Extents = extern struct { x: f64, y: f64, w: f64, h: f64, dx: f64, dy: f64 };
extern fn cairo_image_surface_create_for_data([*]u8, c_int, c_int, c_int, c_int) *Image;
extern fn cairo_surface_status(*Image) c_int;
extern fn cairo_surface_destroy(*Image) void;
extern fn cairo_surface_flush(*Image) void;
extern fn cairo_create(*Image) *Pen;
extern fn cairo_destroy(*Pen) void;
extern fn cairo_scale(*Pen, f64, f64) void;
extern fn cairo_translate(*Pen, f64, f64) void;
extern fn cairo_curve_to(*Pen, f64, f64, f64, f64, f64, f64) void;
extern fn cairo_save(*Pen) void;
extern fn cairo_restore(*Pen) void;
extern fn cairo_new_path(*Pen) void;
extern fn cairo_close_path(*Pen) void;
extern fn cairo_fill_preserve(*Pen) void;
extern fn cairo_line_to(*Pen, f64, f64) void;
extern fn cairo_set_source_rgba(*Pen, f64, f64, f64, f64) void;
extern fn cairo_paint(*Pen) void;
extern fn cairo_select_font_face(*Pen, [*:0]const u8, c_int, c_int) void;
extern fn cairo_set_font_size(*Pen, f64) void;
extern fn cairo_text_extents(*Pen, [*:0]const u8, *Extents) void;
extern fn cairo_move_to(*Pen, f64, f64) void;
extern fn cairo_show_text(*Pen, [*:0]const u8) void;
extern fn cairo_set_line_width(*Pen, f64) void;
extern fn cairo_set_line_cap(*Pen, c_int) void;
extern fn cairo_stroke(*Pen) void;
extern fn cairo_arc(*Pen, f64, f64, f64, f64, f64) void;
extern fn cairo_rectangle(*Pen, f64, f64, f64, f64) void;
extern fn cairo_fill(*Pen) void;
extern fn time(?*isize) isize;
extern fn localtime(*const isize) ?*const anyopaque;
extern fn strftime([*]u8, usize, [*:0]const u8, *const anyopaque) usize;

// Use the same Inter variable font as Aerogel, even on a minimal desktop.
// The Cairo face and its backing FreeType objects live for the process lifetime.
const Face = opaque {};
const Library = opaque {};
const FtFace = opaque {};
extern fn FT_Init_FreeType(*?*Library) c_int;
extern fn FT_New_Memory_Face(*Library, [*]const u8, c_long, c_long, *?*FtFace) c_int;
extern fn cairo_ft_font_face_create_for_ft_face(*FtFace, c_int) *Face;
extern fn cairo_set_font_face(*Pen, *Face) void;
const Options = opaque {};
extern fn cairo_font_options_create() *Options;
extern fn cairo_font_options_set_variations(*Options, [*:0]const u8) void;
extern fn cairo_set_font_options(*Pen, *Options) void;
extern fn cairo_font_options_destroy(*Options) void;

fn inter() ?*Face {
    const data = @embedFile("dist/inter.woff2");
    var lib: ?*Library = null;
    var ft: ?*FtFace = null;
    if (FT_Init_FreeType(&lib) != 0 or FT_New_Memory_Face(lib.?, data, data.len, 0, &ft) != 0) return null;
    return cairo_ft_font_face_create_for_ft_face(ft.?, 0);
}

var face: ?*Face = null;
const pi: f64 = std.math.pi;
const accent = 0xa4b5ff;
const text = 0xefeff7;
const muted = 0xb5b5cb;

fn color(p: *Pen, rgb: u24, alpha: f64) void {
    cairo_set_source_rgba(p, @as(f64, @floatFromInt(rgb >> 16)) / 255, @as(f64, @floatFromInt((rgb >> 8) & 255)) / 255, @as(f64, @floatFromInt(rgb & 255)) / 255, alpha);
}

fn rounded(p: *Pen, x: f64, y: f64, w: f64, h: f64, r: f64) void {
    cairo_arc(p, x + w - r, y + r, r, -pi / 2, 0);
    cairo_arc(p, x + w - r, y + h - r, r, 0, pi / 2);
    cairo_arc(p, x + r, y + h - r, r, pi / 2, pi);
    cairo_arc(p, x + r, y + r, r, pi, 1.5 * pi);
    cairo_close_path(p);
}

fn label(p: *Pen, x: ?f64, baseline: f64, size: f64, weight: [*:0]const u8, value: [*:0]const u8) void {
    const options = cairo_font_options_create();
    defer cairo_font_options_destroy(options);
    cairo_font_options_set_variations(options, weight);
    cairo_set_font_options(p, options);
    cairo_set_font_size(p, size);
    var ext: Extents = undefined;
    cairo_text_extents(p, value, &ext);
    cairo_move_to(p, x orelse -ext.x - ext.w / 2, baseline);
    cairo_show_text(p, value);
    cairo_new_path(p);
}

// Terrain in the two outer corners. Each contour has a slightly different
// slope, with a brighter edge every fifth line like a topographic map.
fn ridge(p: *Pen, blue: bool) void {
    for (0..40) |i| {
        const t = @as(f64, @floatFromInt(i)) / 39;
        const y = 770 - 700 * t;
        const bend: f64 = if (blue) 0.0 else 92.0;
        cairo_move_to(p, -10, y);
        cairo_curve_to(p, 160, y - 5 - 160 * t, 235 - 110 * t, y - 300 + 90 * t, 360 - 55 * t, y - 320 + 110 * t);
        cairo_curve_to(p, 520, y - 347 + 140 * t, 430 + 310 * t, 195 + bend - 260 * t, 690 + 160 * t, 160 + bend - 310 * t);
        cairo_curve_to(p, 910 + 50 * t, 130 + bend - 300 * t, 890 + 80 * t, 260 - 530 * t, 1100, 60 - 430 * t);
        cairo_curve_to(p, 1210, -50 - 320 * t, 1400, 120 - 500 * t, 1580, -40 - 400 * t);
        cairo_line_to(p, 1580, -800);
        cairo_line_to(p, -10, -800);
        cairo_close_path(p);
        const light = @sin(pi * t);
        color(p, if (blue) 0x647abd else 0x8569bc, 0.008 + 0.046 * light * light);
        cairo_fill_preserve(p);
        color(p, if (blue) 0x9ebaff else 0xc6adff, (0.045 + light * 0.22) * @as(f64, if (i % 5 == 0) 1.45 else 0.64));
        cairo_set_line_width(p, if (i % 5 == 0) 1.45 else 1);
        cairo_stroke(p);
    }
}

fn background(p: *Pen, w: f64, h: f64) void {
    color(p, 0x12121b, 1);
    cairo_paint(p);
    cairo_save(p);
    cairo_scale(p, w / 1600, h / 1000);
    ridge(p, true);
    cairo_translate(p, 1600, 1000);
    cairo_scale(p, -1, -1);
    ridge(p, false);
    cairo_restore(p);

    // Small registration marks, with a quiet area around the clock.
    var y: f64 = 36;
    while (y < h) : (y += 72) {
        var x: f64 = 36;
        while (x < w) : (x += 72) {
            if (@abs(x - w / 2) < 200 and @abs(y - h / 2) < 170) continue;
            cairo_rectangle(p, x, y, 1.5, 1.5);
        }
    }
    color(p, accent, 0.24);
    cairo_fill(p);
}

pub const Status = enum { idle, typing, checking, unlocked, failed, overflow, unavailable };

fn field(p: *Pen, status: Status, caps: bool, dots: usize) void {
    const tint: u24 = switch (status) {
        .failed, .overflow => 0xec8796,
        .checking, .unlocked => 0x78cbb8,
        .unavailable => muted,
        else => accent,
    };
    const idle = status == .idle;
    for (0..6) |i| {
        const d: f64 = @floatFromInt(i * 2);
        rounded(p, -165 - d, 56 - d, 330 + 2 * d, 52 + 2 * d, 14 + d);
        color(p, 0x080810, 0.045);
        cairo_fill(p);
    }
    rounded(p, -164.5, 50.5, 329, 51, 13.5);
    color(p, 0x1e1e2e, 1);
    cairo_fill_preserve(p);
    color(p, if (idle) 0x414158 else tint, if (idle) 1 else 0.85);
    cairo_set_line_width(p, 1);
    cairo_stroke(p);

    // Match the launcher's 17px line icons and its compact keyboard hint.
    color(p, if (idle) muted else tint, 1);
    cairo_set_line_width(p, 1.6);
    cairo_arc(p, -139, 74, 4.4, pi, 2 * pi);
    cairo_stroke(p);
    rounded(p, -146, 74, 14, 10.8, 2.3);
    cairo_stroke(p);
    if (status == .typing) {
        for (0..@min(dots, 20)) |i| {
            cairo_arc(p, -114 + 11 * @as(f64, @floatFromInt(i)), 76, 2.8, 0, 2 * pi);
            color(p, text, 1);
            cairo_fill(p);
        }
    } else {
        color(p, if (idle) muted else tint, 1);
        label(p, -117, 81, 15, "wght=460", switch (status) {
            .idle => "Password",
            .typing => unreachable,
            .checking => "Checking…",
            .unlocked => "Unlocked",
            .failed => "Incorrect password",
            .overflow => "Too long · Esc to clear",
            .unavailable => "No keyboard",
        });
    }
    rounded(p, 115.5, 63.5, 34, 25, 6);
    color(p, if (status == .typing) 0x38446e else 0x303044, 1);
    cairo_fill_preserve(p);
    color(p, if (status == .typing) accent else 0x414158, 0.8);
    cairo_set_line_width(p, 1);
    cairo_stroke(p);
    color(p, if (status == .typing) text else muted, 1);
    cairo_set_line_width(p, 1.55);
    cairo_move_to(p, 139, 71);
    cairo_line_to(p, 139, 77);
    cairo_line_to(p, 126, 77);
    cairo_move_to(p, 130, 73);
    cairo_line_to(p, 126, 77);
    cairo_line_to(p, 130, 81);
    cairo_stroke(p);
    if (caps) {
        color(p, 0xe6b467, 1);
        label(p, null, 130, 14, "wght=520", "Caps Lock is on");
    }
}

pub fn paint(bytes: []u8, width: u32, height: u32, status: Status, caps: bool, dots: usize, visibility: f64) void {
    const surface = cairo_image_surface_create_for_data(bytes.ptr, 1, @intCast(width), @intCast(height), @intCast(width * 4));
    defer cairo_surface_destroy(surface);
    const p = cairo_create(surface);
    defer cairo_destroy(p);
    const w: f64 = @floatFromInt(width);
    const h: f64 = @floatFromInt(height);
    background(p, w, h);
    cairo_translate(p, w / 2, h / 2 + 18 * (1 - visibility));
    const zoom = @min(1.45, w / 394, h / 380, @max(1, h / 930));
    const scale = zoom * (0.97 + 0.03 * visibility);
    cairo_scale(p, scale, scale);
    if (face == null) face = inter();
    if (face) |font| cairo_set_font_face(p, font) else cairo_select_font_face(p, "sans-serif", 0, 0);
    cairo_set_line_cap(p, 1);
    const now = time(null);
    if (localtime(&now)) |tm| {
        var buf: [80]u8 = undefined;
        color(p, text, 1);
        if (strftime(&buf, buf.len, "%H:%M", tm) != 0) label(p, null, -34, 100, "wght=540", @ptrCast(&buf));
        color(p, muted, 1);
        if (strftime(&buf, buf.len, "%A, %B %-d", tm) != 0) label(p, null, 5, 18, "wght=500", @ptrCast(&buf));
    }
    field(p, status, caps, dots);
    if (visibility < 1) {
        color(p, 0x090911, 1 - visibility);
        cairo_paint(p);
    }
    cairo_surface_flush(surface);
}
