//! X11 output discovery over libX11 + libXrandr.
//!
//! Xlib does the connection, authentication ($XAUTHORITY) and display
//! selection; RandR 1.5 `XRRGetMonitors` gives the monitor list. libX11 and
//! libXrandr are dlopen'd at runtime so a Wayland-only system without them
//! still starts, and the function types come from the translated Xlib and
//! Xrandr headers (src/c/x11.h, module "x11_c"). Nothing here links libX11.
//!
//! The `xrandr --listmonitors` parser lives here too so outputs.zig can use
//! it as a CLI fallback.

const std = @import("std");
const xc = @import("x11_c");

pub const X11Output = struct {
    name: []const u8,
    x: i32 = 0,
    y: i32 = 0,
    logical_width: u32,
    logical_height: u32,
    scale: f64 = 1.0,
    buffer_width: u32,
    buffer_height: u32,
    make: []const u8 = "",
    model: []const u8 = "",
};

// Signatures are spelled out with the translated Display/Window/Atom types
// rather than @TypeOf(xc.Fn): taking the type of a translated extern decl
// would make the build link libX11 and libXrandr directly.
const OpenDisplayFn = *const fn (?[*:0]const u8) callconv(.c) ?*xc.Display;
const DefaultScreenFn = *const fn (*xc.Display) callconv(.c) c_int;
const RootWindowFn = *const fn (*xc.Display, c_int) callconv(.c) xc.Window;
const CloseDisplayFn = *const fn (*xc.Display) callconv(.c) c_int;
const SetErrorHandlerFn = *const fn (xc.XErrorHandler) callconv(.c) xc.XErrorHandler;
const RRQueryExtensionFn = *const fn (*xc.Display, *c_int, *c_int) callconv(.c) c_int;
const RRQueryVersionFn = *const fn (*xc.Display, *c_int, *c_int) callconv(.c) c_int;
const RRGetMonitorsFn = *const fn (*xc.Display, xc.Window, c_int, *c_int) callconv(.c) ?[*]xc.XRRMonitorInfo;
const RRFreeMonitorsFn = *const fn (?[*]xc.XRRMonitorInfo) callconv(.c) void;
const GetAtomNameFn = *const fn (*xc.Display, xc.Atom) callconv(.c) ?[*:0]u8;
const FreeFn = *const fn (?*anyopaque) callconv(.c) c_int;

/// Xlib's default error handler prints and calls exit(); never let a failed
/// RandR request take the launcher down.
fn ignoreXError(_: ?*xc.Display, _: [*c]xc.XErrorEvent) callconv(.c) c_int {
    return 0;
}

fn openLib(names: []const [:0]const u8) ?*anyopaque {
    for (names) |n| {
        if (std.c.dlopen(n.ptr, .{ .NOW = true })) |h| return h;
    }
    return null;
}

fn sym(comptime F: type, handle: *anyopaque, comptime name: [:0]const u8) !F {
    const p = std.c.dlsym(handle, name.ptr) orelse return error.SymbolMissing;
    return @ptrCast(@alignCast(p));
}

/// Queries RandR monitors through libX11/libXrandr. Results are allocated
/// from `alloc`.
pub fn queryMonitors(alloc: std.mem.Allocator) ![]X11Output {
    const x11 = openLib(&.{ "libX11.so.6", "libX11.so" }) orelse return error.LibX11Missing;
    defer _ = std.c.dlclose(x11);
    const xrandr = openLib(&.{ "libXrandr.so.2", "libXrandr.so" }) orelse return error.LibXrandrMissing;
    defer _ = std.c.dlclose(xrandr);

    const open_display = try sym(OpenDisplayFn, x11, "XOpenDisplay");
    const default_screen = try sym(DefaultScreenFn, x11, "XDefaultScreen");
    const root_window = try sym(RootWindowFn, x11, "XRootWindow");
    const close_display = try sym(CloseDisplayFn, x11, "XCloseDisplay");
    const set_error_handler = try sym(SetErrorHandlerFn, x11, "XSetErrorHandler");
    const rr_query_extension = try sym(RRQueryExtensionFn, xrandr, "XRRQueryExtension");
    const rr_query_version = try sym(RRQueryVersionFn, xrandr, "XRRQueryVersion");
    const rr_get_monitors = try sym(RRGetMonitorsFn, xrandr, "XRRGetMonitors");
    const rr_free_monitors = try sym(RRFreeMonitorsFn, xrandr, "XRRFreeMonitors");
    // XRRMonitorInfo.name is an Atom; its text comes from XGetAtomName.
    const get_atom_name = try sym(GetAtomNameFn, x11, "XGetAtomName");
    const x_free = try sym(FreeFn, x11, "XFree");

    const prev_handler = set_error_handler(ignoreXError);
    defer _ = set_error_handler(prev_handler);

    const dpy = open_display(null) orelse return error.XOpenDisplayFailed;
    defer _ = close_display(dpy);

    var ev_base: c_int = 0;
    var err_base: c_int = 0;
    if (rr_query_extension(dpy, &ev_base, &err_base) == 0) return error.RandrMissing;
    var vmaj: c_int = 0;
    var vmin: c_int = 0;
    if (rr_query_version(dpy, &vmaj, &vmin) == 0) return error.RandrMissing;
    if (vmaj < 1 or (vmaj == 1 and vmin < 5)) return error.RandrTooOld;

    const root = root_window(dpy, default_screen(dpy));
    var nmon: c_int = 0;
    const mons = rr_get_monitors(dpy, root, 1, &nmon) orelse return error.GetMonitorsFailed;
    defer rr_free_monitors(mons);

    var list: std.ArrayList(X11Output) = .empty;
    errdefer list.deinit(alloc);
    const count: usize = if (nmon > 0) @intCast(nmon) else 0;
    for (0..count) |i| {
        const m = mons[i];
        if (m.width <= 0 or m.height <= 0) continue;
        const atom_name = get_atom_name(dpy, m.name);
        defer if (atom_name) |s| {
            _ = x_free(s);
        };
        const name: []const u8 = if (atom_name) |s| std.mem.span(s) else "";
        const name_copy = if (name.len > 0)
            try alloc.dupe(u8, name)
        else
            try std.fmt.allocPrint(alloc, "monitor-{d}", .{i});
        try list.append(alloc, .{
            .name = name_copy,
            .x = m.x,
            .y = m.y,
            .logical_width = @intCast(m.width),
            .logical_height = @intCast(m.height),
            .buffer_width = @intCast(m.width),
            .buffer_height = @intCast(m.height),
        });
    }
    if (list.items.len == 0) return error.NoOutputs;
    std.mem.sort(X11Output, list.items, {}, struct {
        fn lessThan(_: void, a: X11Output, b: X11Output) bool {
            return std.mem.lessThan(u8, a.name, b.name);
        }
    }.lessThan);
    return try list.toOwnedSlice(alloc);
}

// --- xrandr --listmonitors parser ------------------------------------------

// --- xrandr --listmonitors parser ------------------------------------------

/// Parses `xrandr --listmonitors` output:
///   Monitors: 2
///    0: +*eDP-1 1920/344x1080/194+0+0  eDP-1
///    1: +HDMI-1 2560/600x1440/340+1920+0  HDMI-1
pub fn parseXrandrMonitors(alloc: std.mem.Allocator, text: []const u8) ![]X11Output {
    var list: std.ArrayList(X11Output) = .empty;
    errdefer list.deinit(alloc);
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line_raw| {
        const line = std.mem.trim(u8, line_raw, " \t\r");
        if (line.len == 0) continue;
        if (std.mem.startsWith(u8, line, "Monitors:")) continue;
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        var rest = std.mem.trim(u8, line[colon + 1 ..], " \t");
        if (rest.len == 0) continue;
        // Skip + and * markers.
        while (rest.len > 0 and (rest[0] == '+' or rest[0] == '*')) rest = rest[1..];
        var tok = std.mem.tokenizeAny(u8, rest, " \t");
        const name = tok.next() orelse continue;
        const geom = tok.next() orelse continue;
        // Geometry: WIDTH/mmXHEIGHT/mm+X+Y
        const slash1 = std.mem.indexOfScalar(u8, geom, '/') orelse continue;
        const w_str = geom[0..slash1];
        const x_pos = std.mem.indexOfScalar(u8, geom, 'x') orelse continue;
        if (x_pos <= slash1) continue;
        const after_x = geom[x_pos + 1 ..];
        const slash2 = std.mem.indexOfScalar(u8, after_x, '/') orelse continue;
        const h_str = after_x[0..slash2];
        const w = std.fmt.parseInt(u32, w_str, 10) catch continue;
        const h = std.fmt.parseInt(u32, h_str, 10) catch continue;
        if (w == 0 or h == 0) continue;
        // Position: "+X+Y" (either sign) after the height's "/mm".
        var px: i32 = 0;
        var py: i32 = 0;
        const tail = after_x[slash2 + 1 ..];
        if (std.mem.indexOfAny(u8, tail, "+-")) |sx| {
            const pos = tail[sx..];
            if (std.mem.indexOfAnyPos(u8, pos, 1, "+-")) |sy| {
                px = std.fmt.parseInt(i32, pos[0..sy], 10) catch 0;
                py = std.fmt.parseInt(i32, pos[sy..], 10) catch 0;
            }
        }
        try list.append(alloc, .{
            .name = try alloc.dupe(u8, name),
            .x = px,
            .y = py,
            .logical_width = w,
            .logical_height = h,
            .buffer_width = w,
            .buffer_height = h,
        });
    }
    std.mem.sort(X11Output, list.items, {}, struct {
        fn lessThan(_: void, a: X11Output, b: X11Output) bool {
            return std.mem.lessThan(u8, a.name, b.name);
        }
    }.lessThan);
    return try list.toOwnedSlice(alloc);
}

// ---------------------------------------------------------------------------
// Unit tests with fixtures
// ---------------------------------------------------------------------------


test "parse xrandr --listmonitors fixture" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();
    const sample =
        \\Monitors: 2
        \\ 0: +*eDP-1 1920/344x1080/194+0+0  eDP-1
        \\ 1: +HDMI-1 2560/600x1440/340+1920+0  HDMI-1
        \\
    ;
    const outs = try parseXrandrMonitors(alloc, sample);
    try std.testing.expectEqual(@as(usize, 2), outs.len);
    // Sorted: HDMI-1 then eDP-1
    try std.testing.expectEqualStrings("HDMI-1", outs[0].name);
    try std.testing.expectEqual(@as(i32, 1920), outs[0].x);
    try std.testing.expectEqual(@as(i32, 0), outs[0].y);
    try std.testing.expectEqual(@as(u32, 2560), outs[0].logical_width);
    try std.testing.expectEqual(@as(u32, 1440), outs[0].logical_height);
    try std.testing.expectEqualStrings("eDP-1", outs[1].name);
    try std.testing.expectEqual(@as(u32, 1920), outs[1].logical_width);
    try std.testing.expectEqual(@as(u32, 1080), outs[1].logical_height);
}


test "force analysis of the live query path" {
    _ = &queryMonitors;
}
