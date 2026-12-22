//! Exact swaybg geometry math (mirrors swaywm/swaybg background-image.c and
//! main.c get_buffer_size), plus POSIX shell and KDL string quoting.

const std = @import("std");

pub const Mode = enum {
    stretch,
    fill,
    fit,
    center,
    tile,
    solid_color,

    pub fn cliName(self: Mode) []const u8 {
        return switch (self) {
            .stretch => "stretch",
            .fill => "fill",
            .fit => "fit",
            .center => "center",
            .tile => "tile",
            .solid_color => "solid_color",
        };
    }
};

pub const BufferSize = struct {
    width: u32,
    height: u32,
};

pub const Rect = struct {
    /// Destination rectangle in output buffer pixel coordinates.
    dx: f64,
    dy: f64,
    dw: f64,
    dh: f64,
    /// Cairo transform scale factors (dx = origin_x * scale_x, etc.).
    scale_x: f64,
    scale_y: f64,
    /// Cairo source surface origin (passed to cairo_set_source_surface).
    origin_x: f64,
    origin_y: f64,
    /// Whether the pattern repeats across the buffer (tile mode).
    repeat: bool,
    /// Whether an image is drawn at all (false for solid_color).
    draw_image: bool,
};

/// Mirrors swaybg's `get_buffer_size` in main.c with wp_fractional_scale_v1
/// (FRACT_DENOM = 120, round half up).
pub fn getBufferSize(logical_w: u32, logical_h: u32, scale: f64) BufferSize {
    const s = if (scale > 0 and std.math.isFinite(scale)) scale else 1.0;
    const pref_fract_scale: u64 = @intFromFloat(@round(s * 120.0));
    const frac: u64 = if (pref_fract_scale == 0) 120 else pref_fract_scale;
    return .{
        .width = @intCast((@as(u64, logical_w) * frac + 60) / 120),
        .height = @intCast((@as(u64, logical_h) * frac + 60) / 120),
    };
}

/// Exact translation of swaybg's `render_background_image()` in background-image.c.
pub fn computePlacement(
    mode: Mode,
    image_w: u32,
    image_h: u32,
    buffer_w: u32,
    buffer_h: u32,
) Rect {
    const width: f64 = @floatFromInt(image_w);
    const height: f64 = @floatFromInt(image_h);
    const bw: f64 = @floatFromInt(buffer_w);
    const bh: f64 = @floatFromInt(buffer_h);

    if (mode == .solid_color or image_w == 0 or image_h == 0 or buffer_w == 0 or buffer_h == 0) {
        return .{
            .dx = 0,
            .dy = 0,
            .dw = 0,
            .dh = 0,
            .scale_x = 1,
            .scale_y = 1,
            .origin_x = 0,
            .origin_y = 0,
            .repeat = false,
            .draw_image = false,
        };
    }

    switch (mode) {
        .stretch => {
            const sx = bw / width;
            const sy = bh / height;
            return .{
                .dx = 0,
                .dy = 0,
                .dw = width * sx,
                .dh = height * sy,
                .scale_x = sx,
                .scale_y = sy,
                .origin_x = 0,
                .origin_y = 0,
                .repeat = false,
                .draw_image = true,
            };
        },
        .fill => {
            const window_ratio = bw / bh;
            const bg_ratio = width / height;
            if (window_ratio > bg_ratio) {
                const scale = bw / width;
                const oy = bh / 2.0 / scale - height / 2.0;
                return .{
                    .dx = 0,
                    .dy = oy * scale,
                    .dw = width * scale,
                    .dh = height * scale,
                    .scale_x = scale,
                    .scale_y = scale,
                    .origin_x = 0,
                    .origin_y = oy,
                    .repeat = false,
                    .draw_image = true,
                };
            } else {
                const scale = bh / height;
                const ox = bw / 2.0 / scale - width / 2.0;
                return .{
                    .dx = ox * scale,
                    .dy = 0,
                    .dw = width * scale,
                    .dh = height * scale,
                    .scale_x = scale,
                    .scale_y = scale,
                    .origin_x = ox,
                    .origin_y = 0,
                    .repeat = false,
                    .draw_image = true,
                };
            }
        },
        .fit => {
            const window_ratio = bw / bh;
            const bg_ratio = width / height;
            if (window_ratio > bg_ratio) {
                const scale = bh / height;
                const ox = bw / 2.0 / scale - width / 2.0;
                return .{
                    .dx = ox * scale,
                    .dy = 0,
                    .dw = width * scale,
                    .dh = height * scale,
                    .scale_x = scale,
                    .scale_y = scale,
                    .origin_x = ox,
                    .origin_y = 0,
                    .repeat = false,
                    .draw_image = true,
                };
            } else {
                const scale = bw / width;
                const oy = bh / 2.0 / scale - height / 2.0;
                return .{
                    .dx = 0,
                    .dy = oy * scale,
                    .dw = width * scale,
                    .dh = height * scale,
                    .scale_x = scale,
                    .scale_y = scale,
                    .origin_x = 0,
                    .origin_y = oy,
                    .repeat = false,
                    .draw_image = true,
                };
            }
        },
        .center => {
            const ox = bw / 2.0 - width / 2.0;
            const oy = bh / 2.0 - height / 2.0;
            return .{
                .dx = ox,
                .dy = oy,
                .dw = width,
                .dh = height,
                .scale_x = 1,
                .scale_y = 1,
                .origin_x = ox,
                .origin_y = oy,
                .repeat = false,
                .draw_image = true,
            };
        },
        .tile => {
            return .{
                .dx = 0,
                .dy = 0,
                .dw = width,
                .dh = height,
                .scale_x = 1,
                .scale_y = 1,
                .origin_x = 0,
                .origin_y = 0,
                .repeat = true,
                .draw_image = true,
            };
        },
        .solid_color => unreachable,
    }
}

/// POSIX single-quote escaping: wraps in `'...'`, replacing `'` with `'\''`.
/// Inside single quotes, `$`, backticks, `\`, `"`, `*`, spaces, and UTF-8 are literal.
pub fn shellQuoteAlloc(alloc: std.mem.Allocator, s: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    try out.append(alloc, '\'');
    for (s) |ch| {
        if (ch == '\'') {
            try out.appendSlice(alloc, "'\\''");
        } else {
            try out.append(alloc, ch);
        }
    }
    try out.append(alloc, '\'');
    return try out.toOwnedSlice(alloc);
}

/// KDL v2 double-quoted string escaping: escapes `\`, `"`, `\n`, `\r`, `\t`, `\b`,
/// `\f`, and ASCII control characters via `\u{XXXX}`. Unicode text passes through verbatim.
pub fn kdlQuoteAlloc(alloc: std.mem.Allocator, s: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    try out.append(alloc, '"');
    for (s) |ch| {
        switch (ch) {
            '\\' => try out.appendSlice(alloc, "\\\\"),
            '"' => try out.appendSlice(alloc, "\\\""),
            '\n' => try out.appendSlice(alloc, "\\n"),
            '\r' => try out.appendSlice(alloc, "\\r"),
            '\t' => try out.appendSlice(alloc, "\\t"),
            0x08 => try out.appendSlice(alloc, "\\b"),
            0x0c => try out.appendSlice(alloc, "\\f"),
            else => {
                if (ch < 0x20 or ch == 0x7f) {
                    var buf: [8]u8 = undefined;
                    const esc = try std.fmt.bufPrint(&buf, "\\u{{{x}}}", .{ch});
                    try out.appendSlice(alloc, esc);
                } else {
                    try out.append(alloc, ch);
                }
            },
        }
    }
    try out.append(alloc, '"');
    return try out.toOwnedSlice(alloc);
}

pub fn formatShellCommandAlloc(
    alloc: std.mem.Allocator,
    output_name: ?[]const u8,
    image_path: ?[]const u8,
    mode: Mode,
    color_hex: []const u8,
) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);

    try out.appendSlice(alloc, "swaybg");
    if (output_name) |name| {
        if (name.len > 0) {
            try out.appendSlice(alloc, " -o ");
            const q = try shellQuoteAlloc(alloc, name);
            defer alloc.free(q);
            // Output names like eDP-1 don't need quotes; quote only if unsafe.
            if (isSimpleToken(name)) {
                try out.appendSlice(alloc, name);
            } else {
                try out.appendSlice(alloc, q);
            }
        }
    }
    if (mode != .solid_color) {
        if (image_path) |p| {
            const qp = try shellQuoteAlloc(alloc, p);
            defer alloc.free(qp);
            try out.appendSlice(alloc, " -i ");
            try out.appendSlice(alloc, qp);
        }
        try out.appendSlice(alloc, " -m ");
        try out.appendSlice(alloc, mode.cliName());
    }
    const qc = try shellQuoteAlloc(alloc, color_hex);
    defer alloc.free(qc);
    try out.appendSlice(alloc, " -c ");
    try out.appendSlice(alloc, qc);
    return try out.toOwnedSlice(alloc);
}

pub fn formatNiriLineAlloc(
    alloc: std.mem.Allocator,
    output_name: ?[]const u8,
    image_path: ?[]const u8,
    mode: Mode,
    color_hex: []const u8,
) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);

    try out.appendSlice(alloc, "spawn-at-startup \"swaybg\"");
    if (output_name) |name| {
        if (name.len > 0) {
            const qn = try kdlQuoteAlloc(alloc, name);
            defer alloc.free(qn);
            try out.appendSlice(alloc, " \"-o\" ");
            try out.appendSlice(alloc, qn);
        }
    }
    if (mode != .solid_color) {
        if (image_path) |p| {
            const qp = try kdlQuoteAlloc(alloc, p);
            defer alloc.free(qp);
            try out.appendSlice(alloc, " \"-i\" ");
            try out.appendSlice(alloc, qp);
        }
        try out.appendSlice(alloc, " \"-m\" \"");
        try out.appendSlice(alloc, mode.cliName());
        try out.append(alloc, '"');
    }
    const qc = try kdlQuoteAlloc(alloc, color_hex);
    defer alloc.free(qc);
    try out.appendSlice(alloc, " \"-c\" ");
    try out.appendSlice(alloc, qc);
    return try out.toOwnedSlice(alloc);
}

fn isSimpleToken(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |ch| {
        const ok = (ch >= 'a' and ch <= 'z') or
            (ch >= 'A' and ch <= 'Z') or
            (ch >= '0' and ch <= '9') or
            ch == '-' or ch == '_' or ch == '.' or ch == ':';
        if (!ok) return false;
    }
    return true;
}

// ---------------------------------------------------------------------------
// Unit tests
// ---------------------------------------------------------------------------

test "buffer size matches swaybg fractional scale rounding" {
    try std.testing.expectEqual(BufferSize{ .width = 1920, .height = 1080 }, getBufferSize(1920, 1080, 1.0));
    try std.testing.expectEqual(BufferSize{ .width = 1920, .height = 1080 }, getBufferSize(1536, 864, 1.25));
    try std.testing.expectEqual(BufferSize{ .width = 3840, .height = 2160 }, getBufferSize(1920, 1080, 2.0));
    // Odd fractional rounding half-up: (1001 * 150 + 60) / 120 = 1251
    try std.testing.expectEqual(BufferSize{ .width = 1251, .height = 626 }, getBufferSize(1001, 501, 1.25));
}

test "stretch fills entire output ignoring aspect ratio" {
    const r = computePlacement(.stretch, 800, 1200, 1920, 1080);
    try std.testing.expectApproxEqAbs(@as(f64, 0), r.dx, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 0), r.dy, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 1920), r.dw, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 1080), r.dh, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 2.4), r.scale_x, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 0.9), r.scale_y, 1e-6);
    try std.testing.expect(!r.repeat);
    try std.testing.expect(r.draw_image);
}

test "fill crops vertically for portrait image on landscape output" {
    // window_ratio = 16/9 = 1.777..., bg_ratio = 1000/2000 = 0.5 -> window_ratio > bg_ratio
    // scale = 1920 / 1000 = 1.92
    // oy = 1080 / 2 / 1.92 - 2000 / 2 = 281.25 - 1000 = -718.75
    // dy = oy * scale = -1380
    const r = computePlacement(.fill, 1000, 2000, 1920, 1080);
    try std.testing.expectApproxEqAbs(@as(f64, 1.92), r.scale_x, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 0), r.origin_x, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, -718.75), r.origin_y, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 0), r.dx, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, -1380), r.dy, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 1920), r.dw, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 3840), r.dh, 1e-6);
}

test "fill crops horizontally for ultrawide image on 16:9 output" {
    // bg_ratio = 3440/1080 > 1920/1080 -> scale = 1080 / 1080 = 1.0
    // ox = 1920 / 2 / 1.0 - 3440 / 2 = 960 - 1720 = -760
    const r = computePlacement(.fill, 3440, 1080, 1920, 1080);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), r.scale_x, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, -760), r.dx, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 0), r.dy, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 3440), r.dw, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 1080), r.dh, 1e-6);
}

test "fit pillarboxes portrait image and letterboxes ultrawide image" {
    // Portrait 1000x2000 on 1920x1080: scale = 1080/2000 = 0.54
    // dw = 540, dx = (1920 - 540)/2 = 690
    const rp = computePlacement(.fit, 1000, 2000, 1920, 1080);
    try std.testing.expectApproxEqAbs(@as(f64, 0.54), rp.scale_x, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 690), rp.dx, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 0), rp.dy, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 540), rp.dw, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 1080), rp.dh, 1e-6);

    // Ultrawide 3840x1080 on 1920x1080: scale = 1920/3840 = 0.5
    // dh = 540, dy = (1080 - 540)/2 = 270
    const ru = computePlacement(.fit, 3840, 1080, 1920, 1080);
    try std.testing.expectApproxEqAbs(@as(f64, 0.5), ru.scale_x, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 0), ru.dx, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 270), ru.dy, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 1920), ru.dw, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 540), ru.dh, 1e-6);
}

test "center keeps 1:1 buffer pixels including odd sizes and oversized images" {
    // Odd image on even output -> half-pixel offset matching swaybg C double math
    const r_odd = computePlacement(.center, 1001, 501, 1920, 1080);
    try std.testing.expectApproxEqAbs(@as(f64, 459.5), r_odd.dx, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 289.5), r_odd.dy, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 1001), r_odd.dw, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 501), r_odd.dh, 1e-6);

    // Oversized image -> negative offsets, crops equally on both sides
    const r_big = computePlacement(.center, 2560, 1440, 1920, 1080);
    try std.testing.expectApproxEqAbs(@as(f64, -320), r_big.dx, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, -180), r_big.dy, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 2560), r_big.dw, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 1440), r_big.dh, 1e-6);
}

test "tile starts at origin 0,0 with repeat and 1:1 scale" {
    const r = computePlacement(.tile, 128, 96, 1920, 1080);
    try std.testing.expectApproxEqAbs(@as(f64, 0), r.dx, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 0), r.dy, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 128), r.dw, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 96), r.dh, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 1), r.scale_x, 1e-6);
    try std.testing.expect(r.repeat);
    try std.testing.expect(r.draw_image);
}

test "solid_color draws no image" {
    const r = computePlacement(.solid_color, 1920, 1080, 1920, 1080);
    try std.testing.expect(!r.draw_image);
}

test "shell and KDL quoting handle spaces, quotes, unicode, $, backticks, backslashes" {
    const alloc = std.testing.allocator;
    const tricky = "/home/david/Pictures/it's $HOME `date` \"hi\" café\\bg.png";

    const sh = try shellQuoteAlloc(alloc, tricky);
    defer alloc.free(sh);
    try std.testing.expectEqualStrings(
        "'/home/david/Pictures/it'\\''s $HOME `date` \"hi\" café\\bg.png'",
        sh,
    );

    const kdl = try kdlQuoteAlloc(alloc, tricky);
    defer alloc.free(kdl);
    try std.testing.expectEqualStrings(
        "\"/home/david/Pictures/it's $HOME `date` \\\"hi\\\" café\\\\bg.png\"",
        kdl,
    );

    const cmd = try formatShellCommandAlloc(alloc, "eDP-1", tricky, .fill, "#1e1e2e");
    defer alloc.free(cmd);
    try std.testing.expectEqualStrings(
        "swaybg -o eDP-1 -i '/home/david/Pictures/it'\\''s $HOME `date` \"hi\" café\\bg.png' -m fill -c '#1e1e2e'",
        cmd,
    );

    const cmd_all = try formatShellCommandAlloc(alloc, null, "/abs/path.jpg", .fit, "#1e1e2e");
    defer alloc.free(cmd_all);
    try std.testing.expectEqualStrings("swaybg -i '/abs/path.jpg' -m fit -c '#1e1e2e'", cmd_all);

    const niri_all = try formatNiriLineAlloc(alloc, null, "/abs/path.jpg", .fill, "#1e1e2e");
    defer alloc.free(niri_all);
    try std.testing.expectEqualStrings(
        "spawn-at-startup \"swaybg\" \"-i\" \"/abs/path.jpg\" \"-m\" \"fill\" \"-c\" \"#1e1e2e\"",
        niri_all,
    );

    const niri_solid = try formatNiriLineAlloc(alloc, null, null, .solid_color, "#1e1e2e");
    defer alloc.free(niri_solid);
    try std.testing.expectEqualStrings(
        "spawn-at-startup \"swaybg\" \"-c\" \"#1e1e2e\"",
        niri_solid,
    );
}
