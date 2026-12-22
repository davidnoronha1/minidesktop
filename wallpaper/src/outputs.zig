//! Compositor-independent output discovery.
//!
//! Primary paths are native protocol clients: pure-Zig Wayland (wl_output +
//! xdg-output) and pure-Zig X11/RandR GetMonitors. Fallbacks: dlopen'd
//! libX11/libXrandr, `xrandr --listmonitors`, then `niri msg`, `swaymsg`, and
//! `wlr-randr`, then manual entry.

const std = @import("std");
const wayland_mod = @import("wayland.zig");
const x11_mod = @import("x11.zig");

pub const OutputInfo = struct {
    name: []const u8,
    /// Position in the global (logical) layout; used by backends whose
    /// tiling is anchored to the whole screen (feh/X root tiling, GNOME).
    x: i32 = 0,
    y: i32 = 0,
    logical_width: u32,
    logical_height: u32,
    scale: f64,
    buffer_width: u32,
    buffer_height: u32,
    make: []const u8 = "",
    model: []const u8 = "",
};

pub const DiscoveryResult = struct {
    source: []const u8,
    outputs: []OutputInfo,
};

fn computeBufferDim(logical: u32, scale: f64) u32 {
    const s = if (scale > 0 and std.math.isFinite(scale)) scale else 1.0;
    const pref_fract: u64 = @intFromFloat(@round(s * 120.0));
    const frac: u64 = if (pref_fract == 0) 120 else pref_fract;
    return @intCast((@as(u64, logical) * frac + 60) / 120);
}

// The compositor CLIs' JSON, limited to the fields used here. Unknown fields are
// ignored; std.json does the type checking.
const json_options: std.json.ParseOptions = .{ .ignore_unknown_fields = true };

const Rect = struct {
    x: i32 = 0,
    y: i32 = 0,
    width: u32 = 0,
    height: u32 = 0,
    /// Only niri puts the scale here.
    scale: f64 = 1.0,
};

const NiriOutput = struct {
    name: ?[]const u8 = null,
    make: ?[]const u8 = null,
    model: ?[]const u8 = null,
    /// Null for a disabled output.
    logical: ?Rect = null,
};

const SwayOutput = struct {
    name: []const u8 = "",
    make: ?[]const u8 = null,
    model: ?[]const u8 = null,
    active: bool = true,
    scale: ?f64 = null,
    rect: ?Rect = null,
};

const WlrOutput = struct {
    name: []const u8 = "",
    make: ?[]const u8 = null,
    model: ?[]const u8 = null,
    enabled: bool = true,
    scale: f64 = 1.0,
    transform: []const u8 = "normal",
    position: ?struct { x: i32 = 0, y: i32 = 0 } = null,
    modes: []const struct { width: u32 = 0, height: u32 = 0, current: bool = false } = &.{},
};

/// Parses `niri msg --json outputs`: an object keyed by output name.
pub fn parseNiriOutputs(alloc: std.mem.Allocator, json_text: []const u8) ![]OutputInfo {
    var parsed = try std.json.parseFromSlice(std.json.ArrayHashMap(NiriOutput), alloc, json_text, json_options);
    defer parsed.deinit();

    var list: std.ArrayList(OutputInfo) = .empty;
    errdefer list.deinit(alloc);

    var it = parsed.value.map.iterator();
    while (it.next()) |entry| {
        const out = entry.value_ptr.*;
        const logical = out.logical orelse continue;
        if (logical.width == 0 or logical.height == 0) continue;
        const name = out.name orelse "";

        try list.append(alloc, .{
            .name = try alloc.dupe(u8, if (name.len > 0) name else entry.key_ptr.*),
            .x = logical.x,
            .y = logical.y,
            .logical_width = logical.width,
            .logical_height = logical.height,
            .scale = logical.scale,
            .buffer_width = computeBufferDim(logical.width, logical.scale),
            .buffer_height = computeBufferDim(logical.height, logical.scale),
            .make = try alloc.dupe(u8, out.make orelse ""),
            .model = try alloc.dupe(u8, out.model orelse ""),
        });
    }

    sortOutputs(list.items);
    return try list.toOwnedSlice(alloc);
}

/// Parses `swaymsg -t get_outputs`: an array of outputs.
pub fn parseSwayOutputs(alloc: std.mem.Allocator, json_text: []const u8) ![]OutputInfo {
    var parsed = try std.json.parseFromSlice([]const SwayOutput, alloc, json_text, json_options);
    defer parsed.deinit();

    var list: std.ArrayList(OutputInfo) = .empty;
    errdefer list.deinit(alloc);

    for (parsed.value) |out| {
        const rect = out.rect orelse continue;
        if (!out.active or out.name.len == 0 or rect.width == 0 or rect.height == 0) continue;
        const scale = out.scale orelse 1.0;

        try list.append(alloc, .{
            .name = try alloc.dupe(u8, out.name),
            .x = rect.x,
            .y = rect.y,
            .logical_width = rect.width,
            .logical_height = rect.height,
            .scale = scale,
            .buffer_width = computeBufferDim(rect.width, scale),
            .buffer_height = computeBufferDim(rect.height, scale),
            .make = try alloc.dupe(u8, out.make orelse ""),
            .model = try alloc.dupe(u8, out.model orelse ""),
        });
    }

    sortOutputs(list.items);
    return try list.toOwnedSlice(alloc);
}

/// Parses `wlr-randr --json`: an array of outputs, sizes given as pixel modes.
pub fn parseWlrRandrOutputs(alloc: std.mem.Allocator, json_text: []const u8) ![]OutputInfo {
    var parsed = try std.json.parseFromSlice([]const WlrOutput, alloc, json_text, json_options);
    defer parsed.deinit();

    var list: std.ArrayList(OutputInfo) = .empty;
    errdefer list.deinit(alloc);

    for (parsed.value) |out| {
        if (!out.enabled or out.name.len == 0) continue;
        const mode = for (out.modes) |m| {
            if (m.current) break m;
        } else continue;
        if (mode.width == 0 or mode.height == 0) continue;

        const rotated = for ([_][]const u8{ "90", "270", "flipped-90", "flipped-270" }) |t| {
            if (std.mem.eql(u8, out.transform, t)) break true;
        } else false;
        const eff_w = if (rotated) mode.height else mode.width;
        const eff_h = if (rotated) mode.width else mode.height;
        const divisor = if (out.scale > 0) out.scale else 1.0;

        try list.append(alloc, .{
            .name = try alloc.dupe(u8, out.name),
            .x = if (out.position) |p| p.x else 0,
            .y = if (out.position) |p| p.y else 0,
            .logical_width = @intFromFloat(@round(@as(f64, @floatFromInt(eff_w)) / divisor)),
            .logical_height = @intFromFloat(@round(@as(f64, @floatFromInt(eff_h)) / divisor)),
            .scale = out.scale,
            .buffer_width = eff_w,
            .buffer_height = eff_h,
            .make = try alloc.dupe(u8, out.make orelse ""),
            .model = try alloc.dupe(u8, out.model orelse ""),
        });
    }

    sortOutputs(list.items);
    return try list.toOwnedSlice(alloc);
}

fn sortOutputs(items: []OutputInfo) void {
    std.mem.sort(OutputInfo, items, {}, struct {
        fn lessThan(_: void, a: OutputInfo, b: OutputInfo) bool {
            return std.mem.lessThan(u8, a.name, b.name);
        }
    }.lessThan);
}

fn runCapture(alloc: std.mem.Allocator, io: std.Io, argv: []const []const u8) ![]u8 {
    const res = try std.process.run(alloc, io, .{
        .argv = argv,
        .stdout_limit = .limited(256 * 1024),
        .stderr_limit = .limited(16 * 1024),
    });
    defer alloc.free(res.stderr);
    switch (res.term) {
        .exited => |code| if (code == 0) return res.stdout,
        else => {},
    }
    alloc.free(res.stdout);
    return error.CommandFailed;
}

fn fromWayland(alloc: std.mem.Allocator, raw: []const wayland_mod.RawOutput) ![]OutputInfo {
    const list = try alloc.alloc(OutputInfo, raw.len);
    for (raw, 0..) |o, i| {
        list[i] = .{
            .name = o.name,
            .x = o.x,
            .y = o.y,
            .logical_width = o.logical_width,
            .logical_height = o.logical_height,
            .scale = o.scale,
            .buffer_width = o.buffer_width,
            .buffer_height = o.buffer_height,
            .make = o.make,
            .model = o.model,
        };
    }
    return list;
}

fn fromX11(alloc: std.mem.Allocator, raw: []const x11_mod.X11Output) ![]OutputInfo {
    const list = try alloc.alloc(OutputInfo, raw.len);
    for (raw, 0..) |o, i| {
        list[i] = .{
            .name = o.name,
            .x = o.x,
            .y = o.y,
            .logical_width = o.logical_width,
            .logical_height = o.logical_height,
            .scale = o.scale,
            .buffer_width = o.buffer_width,
            .buffer_height = o.buffer_height,
            .make = o.make,
            .model = o.model,
        };
    }
    return list;
}

fn nonEmpty(env: *const std.process.Environ.Map, key: []const u8) bool {
    const v = env.get(key) orelse return false;
    return v.len > 0;
}

fn tryWayland(alloc: std.mem.Allocator, env: *const std.process.Environ.Map) ?DiscoveryResult {
    if (!nonEmpty(env, "WAYLAND_DISPLAY")) return null;
    const raw = wayland_mod.queryOutputs(alloc, env) catch return null;
    if (raw.len == 0) return null;
    const list = fromWayland(alloc, raw) catch return null;
    return .{ .source = "wayland", .outputs = list };
}

fn tryX11(alloc: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map) ?DiscoveryResult {
    if (!nonEmpty(env, "DISPLAY")) return null;
    if (x11_mod.queryPureZig(alloc, env)) |raw| {
        if (raw.len > 0) {
            if (fromX11(alloc, raw)) |list| return .{ .source = "x11", .outputs = list } else |_| {}
        }
    } else |_| {}
    if (x11_mod.queryViaLibXrandr(alloc)) |raw| {
        if (raw.len > 0) {
            if (fromX11(alloc, raw)) |list| return .{ .source = "libXrandr", .outputs = list } else |_| {}
        }
    } else |_| {}
    if (runCapture(alloc, io, &.{ "xrandr", "--listmonitors" })) |out| {
        defer alloc.free(out);
        if (x11_mod.parseXrandrMonitors(alloc, out)) |raw| {
            if (raw.len > 0) {
                if (fromX11(alloc, raw)) |list| return .{ .source = "xrandr", .outputs = list } else |_| {}
            }
        } else |_| {}
    } else |_| {}
    return null;
}

/// Compositor CLIs, kept only as fallbacks for when the native Wayland
/// client fails (e.g. a compositor without wl_output v4 names).
fn tryCompositorCli(alloc: std.mem.Allocator, io: std.Io) ?DiscoveryResult {
    const Cli = struct {
        argv: []const []const u8,
        source: []const u8,
        parse: *const fn (std.mem.Allocator, []const u8) anyerror![]OutputInfo,
    };
    const clis = [_]Cli{
        .{ .argv = &.{ "niri", "msg", "--json", "outputs" }, .source = "niri", .parse = parseNiriOutputs },
        .{ .argv = &.{ "swaymsg", "-t", "get_outputs" }, .source = "sway", .parse = parseSwayOutputs },
        .{ .argv = &.{ "wlr-randr", "--json" }, .source = "wlr-randr", .parse = parseWlrRandrOutputs },
    };
    for (clis) |cli| {
        const out = runCapture(alloc, io, cli.argv) catch continue;
        defer alloc.free(out);
        const list = cli.parse(alloc, out) catch continue;
        if (list.len > 0) return .{ .source = cli.source, .outputs = list };
    }
    return null;
}

/// Discovers outputs without depending on any one compositor. For the
/// session's own display server the native protocol client runs first:
///   Wayland: pure-Zig wl_output/xdg-output -> niri msg / swaymsg /
///            wlr-randr -> (Xwayland RandR as a last resort)
///   X11:     pure-Zig RandR GetMonitors -> dlopen libXrandr ->
///            xrandr --listmonitors
/// and finally an empty list, which makes the UI offer manual entry.
/// `alloc` should be an arena: results are not individually freeable.
pub fn discover(alloc: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map) DiscoveryResult {
    const xdg_type = env.get("XDG_SESSION_TYPE") orelse "";
    const prefer_x11 = std.ascii.eqlIgnoreCase(xdg_type, "x11") or
        (!nonEmpty(env, "WAYLAND_DISPLAY") and nonEmpty(env, "DISPLAY"));

    if (prefer_x11) {
        if (tryX11(alloc, io, env)) |r| return r;
        if (tryWayland(alloc, env)) |r| return r;
    } else {
        if (tryWayland(alloc, env)) |r| return r;
        if (tryCompositorCli(alloc, io)) |r| return r;
        if (tryX11(alloc, io, env)) |r| return r;
    }
    return .{ .source = "manual", .outputs = &.{} };
}

// ---------------------------------------------------------------------------
// Unit tests
// ---------------------------------------------------------------------------

test "parse niri outputs with multiple monitors and fractional/integer scales" {
    const sample =
        \\{
        \\  "eDP-1": {
        \\    "name": "eDP-1",
        \\    "make": "BOE",
        \\    "model": "NV140FHM",
        \\    "logical": { "x": 0, "y": 0, "width": 1536, "height": 864, "scale": 1.25, "transform": "Normal" }
        \\  },
        \\  "DP-1": {
        \\    "name": "DP-1",
        \\    "make": "Dell Inc.",
        \\    "model": "U2723QE",
        \\    "logical": { "x": 1536, "y": 0, "width": 1920, "height": 1080, "scale": 2.0, "transform": "Normal" }
        \\  },
        \\  "HDMI-A-1": {
        \\    "name": "HDMI-A-1",
        \\    "make": "LG",
        \\    "model": "Disabled",
        \\    "logical": null
        \\  }
        \\}
    ;

    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const list = try parseNiriOutputs(arena_state.allocator(), sample);

    try std.testing.expectEqual(@as(usize, 2), list.len);
    // Sorted alphabetically: DP-1 then eDP-1
    try std.testing.expectEqualStrings("DP-1", list[0].name);
    try std.testing.expectEqual(@as(i32, 1536), list[0].x);
    try std.testing.expectEqual(@as(i32, 0), list[0].y);
    try std.testing.expectEqual(@as(u32, 1920), list[0].logical_width);
    try std.testing.expectEqual(@as(u32, 1080), list[0].logical_height);
    try std.testing.expectApproxEqAbs(@as(f64, 2.0), list[0].scale, 1e-6);
    try std.testing.expectEqual(@as(u32, 3840), list[0].buffer_width);
    try std.testing.expectEqual(@as(u32, 2160), list[0].buffer_height);

    try std.testing.expectEqualStrings("eDP-1", list[1].name);
    try std.testing.expectEqual(@as(u32, 1536), list[1].logical_width);
    try std.testing.expectEqual(@as(u32, 864), list[1].logical_height);
    try std.testing.expectApproxEqAbs(@as(f64, 1.25), list[1].scale, 1e-6);
    try std.testing.expectEqual(@as(u32, 1920), list[1].buffer_width);
    try std.testing.expectEqual(@as(u32, 1080), list[1].buffer_height);
}

test "parse swaymsg outputs ignores inactive outputs" {
    const sample =
        \\[
        \\  { "name": "eDP-1", "active": true, "scale": 1.0, "rect": { "x": -1920, "y": 120, "width": 1920, "height": 1080 }, "make": "BOE", "model": "Panel" },
        \\  { "name": "HDMI-A-1", "active": false, "scale": 1.0, "rect": { "width": 1920, "height": 1080 } }
        \\]
    ;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const list = try parseSwayOutputs(arena_state.allocator(), sample);
    try std.testing.expectEqual(@as(usize, 1), list.len);
    try std.testing.expectEqualStrings("eDP-1", list[0].name);
    try std.testing.expectEqual(@as(i32, -1920), list[0].x);
    try std.testing.expectEqual(@as(i32, 120), list[0].y);
    try std.testing.expectEqual(@as(u32, 1920), list[0].buffer_width);
}

test "parse wlr-randr outputs handles transform rotation and scale" {
    const sample =
        \\[
        \\  {
        \\    "name": "DP-2",
        \\    "enabled": true,
        \\    "scale": 1.5,
        \\    "transform": "90",
        \\    "modes": [
        \\      { "width": 3840, "height": 2160, "current": true },
        \\      { "width": 1920, "height": 1080, "current": false }
        \\    ]
        \\  }
        \\]
    ;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const list = try parseWlrRandrOutputs(arena_state.allocator(), sample);
    try std.testing.expectEqual(@as(usize, 1), list.len);
    try std.testing.expectEqualStrings("DP-2", list[0].name);
    try std.testing.expectEqual(@as(u32, 2160), list[0].buffer_width);
    try std.testing.expectEqual(@as(u32, 3840), list[0].buffer_height);
    try std.testing.expectEqual(@as(u32, 1440), list[0].logical_width);
    try std.testing.expectEqual(@as(u32, 2560), list[0].logical_height);
}
