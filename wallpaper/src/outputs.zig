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

fn jsonFloat(v: std.json.Value) ?f64 {
    return switch (v) {
        .float => |f| f,
        .integer => |i| @floatFromInt(i),
        .number_string => |s| std.fmt.parseFloat(f64, s) catch null,
        else => null,
    };
}

fn jsonU32(v: std.json.Value) ?u32 {
    return switch (v) {
        .integer => |i| if (i >= 0 and i <= std.math.maxInt(u32)) @intCast(i) else null,
        .float => |f| if (f >= 0 and f <= @as(f64, std.math.maxInt(u32))) @intFromFloat(@round(f)) else null,
        else => null,
    };
}

fn jsonI32(v: ?std.json.Value) i32 {
    const val = v orelse return 0;
    return switch (val) {
        .integer => |i| std.math.cast(i32, i) orelse 0,
        .float => |f| if (std.math.isFinite(f) and @abs(f) < 1e9) @intFromFloat(@round(f)) else 0,
        else => 0,
    };
}

fn jsonStr(v: std.json.Value) []const u8 {
    return switch (v) {
        .string => |s| s,
        else => "",
    };
}

/// Parses `niri msg --json outputs`.
/// Shape: `{ "eDP-1": { "name": "eDP-1", "make": "...", "model": "...", "logical": { "width": 1920, "height": 1080, "scale": 1.0 } } }`
pub fn parseNiriOutputs(alloc: std.mem.Allocator, json_text: []const u8) ![]OutputInfo {
    var parsed = try std.json.parseFromSlice(std.json.Value, alloc, json_text, .{});
    defer parsed.deinit();

    if (parsed.value != .object) return error.InvalidOutputJson;

    var list: std.ArrayList(OutputInfo) = .empty;
    errdefer list.deinit(alloc);

    var it = parsed.value.object.iterator();
    while (it.next()) |entry| {
        const obj_val = entry.value_ptr.*;
        if (obj_val != .object) continue;
        const obj = obj_val.object;

        const logical_val = obj.get("logical") orelse continue;
        if (logical_val != .object) continue;
        const logical = logical_val.object;

        const lw = jsonU32(logical.get("width") orelse continue) orelse continue;
        const lh = jsonU32(logical.get("height") orelse continue) orelse continue;
        if (lw == 0 or lh == 0) continue;

        const scale = if (logical.get("scale")) |sv| (jsonFloat(sv) orelse 1.0) else 1.0;
        const name_raw = if (obj.get("name")) |nv| jsonStr(nv) else entry.key_ptr.*;
        const name = try alloc.dupe(u8, if (name_raw.len > 0) name_raw else entry.key_ptr.*);
        const make = try alloc.dupe(u8, if (obj.get("make")) |mv| jsonStr(mv) else "");
        const model = try alloc.dupe(u8, if (obj.get("model")) |mv| jsonStr(mv) else "");

        try list.append(alloc, .{
            .name = name,
            .x = jsonI32(logical.get("x")),
            .y = jsonI32(logical.get("y")),
            .logical_width = lw,
            .logical_height = lh,
            .scale = scale,
            .buffer_width = computeBufferDim(lw, scale),
            .buffer_height = computeBufferDim(lh, scale),
            .make = make,
            .model = model,
        });
    }

    sortOutputs(list.items);
    return try list.toOwnedSlice(alloc);
}

/// Parses `swaymsg -t get_outputs`.
/// Shape: `[ { "name": "eDP-1", "active": true, "scale": 1.0, "rect": { "width": 1920, "height": 1080 }, ... } ]`
pub fn parseSwayOutputs(alloc: std.mem.Allocator, json_text: []const u8) ![]OutputInfo {
    var parsed = try std.json.parseFromSlice(std.json.Value, alloc, json_text, .{});
    defer parsed.deinit();

    if (parsed.value != .array) return error.InvalidOutputJson;

    var list: std.ArrayList(OutputInfo) = .empty;
    errdefer list.deinit(alloc);

    for (parsed.value.array.items) |item| {
        if (item != .object) continue;
        const obj = item.object;
        if (obj.get("active")) |av| {
            if (av == .bool and !av.bool) continue;
        }
        const rect_val = obj.get("rect") orelse continue;
        if (rect_val != .object) continue;
        const rect = rect_val.object;
        const lw = jsonU32(rect.get("width") orelse continue) orelse continue;
        const lh = jsonU32(rect.get("height") orelse continue) orelse continue;
        if (lw == 0 or lh == 0) continue;

        const scale = if (obj.get("scale")) |sv| (jsonFloat(sv) orelse 1.0) else 1.0;
        const name_raw = if (obj.get("name")) |nv| jsonStr(nv) else "";
        if (name_raw.len == 0) continue;

        try list.append(alloc, .{
            .name = try alloc.dupe(u8, name_raw),
            .x = jsonI32(rect.get("x")),
            .y = jsonI32(rect.get("y")),
            .logical_width = lw,
            .logical_height = lh,
            .scale = scale,
            .buffer_width = computeBufferDim(lw, scale),
            .buffer_height = computeBufferDim(lh, scale),
            .make = try alloc.dupe(u8, if (obj.get("make")) |mv| jsonStr(mv) else ""),
            .model = try alloc.dupe(u8, if (obj.get("model")) |mv| jsonStr(mv) else ""),
        });
    }

    sortOutputs(list.items);
    return try list.toOwnedSlice(alloc);
}

/// Parses `wlr-randr --json`.
/// Shape: `[ { "name": "eDP-1", "enabled": true, "scale": 1.0, "transform": "normal", "modes": [ { "width": 1920, "height": 1080, "current": true } ] } ]`
pub fn parseWlrRandrOutputs(alloc: std.mem.Allocator, json_text: []const u8) ![]OutputInfo {
    var parsed = try std.json.parseFromSlice(std.json.Value, alloc, json_text, .{});
    defer parsed.deinit();

    if (parsed.value != .array) return error.InvalidOutputJson;

    var list: std.ArrayList(OutputInfo) = .empty;
    errdefer list.deinit(alloc);

    for (parsed.value.array.items) |item| {
        if (item != .object) continue;
        const obj = item.object;
        if (obj.get("enabled")) |ev| {
            if (ev == .bool and !ev.bool) continue;
        }
        const name_raw = if (obj.get("name")) |nv| jsonStr(nv) else "";
        if (name_raw.len == 0) continue;

        const modes_val = obj.get("modes") orelse continue;
        if (modes_val != .array) continue;

        var mode_w: u32 = 0;
        var mode_h: u32 = 0;
        for (modes_val.array.items) |mv| {
            if (mv != .object) continue;
            const mobj = mv.object;
            if (mobj.get("current")) |cv| {
                if (cv == .bool and cv.bool) {
                    mode_w = jsonU32(mobj.get("width") orelse continue) orelse continue;
                    mode_h = jsonU32(mobj.get("height") orelse continue) orelse continue;
                    break;
                }
            }
        }
        if (mode_w == 0 or mode_h == 0) continue;

        const transform = if (obj.get("transform")) |tv| jsonStr(tv) else "normal";
        const rotated = std.mem.eql(u8, transform, "90") or
            std.mem.eql(u8, transform, "270") or
            std.mem.eql(u8, transform, "flipped-90") or
            std.mem.eql(u8, transform, "flipped-270");
        const eff_w = if (rotated) mode_h else mode_w;
        const eff_h = if (rotated) mode_w else mode_h;

        const scale = if (obj.get("scale")) |sv| (jsonFloat(sv) orelse 1.0) else 1.0;
        const lw: u32 = @intFromFloat(@round(@as(f64, @floatFromInt(eff_w)) / (if (scale > 0) scale else 1.0)));
        const lh: u32 = @intFromFloat(@round(@as(f64, @floatFromInt(eff_h)) / (if (scale > 0) scale else 1.0)));

        const pos = if (obj.get("position")) |pv| (if (pv == .object) pv.object else null) else null;
        try list.append(alloc, .{
            .name = try alloc.dupe(u8, name_raw),
            .x = if (pos) |p| jsonI32(p.get("x")) else 0,
            .y = if (pos) |p| jsonI32(p.get("y")) else 0,
            .logical_width = lw,
            .logical_height = lh,
            .scale = scale,
            .buffer_width = eff_w,
            .buffer_height = eff_h,
            .make = try alloc.dupe(u8, if (obj.get("make")) |mv| jsonStr(mv) else ""),
            .model = try alloc.dupe(u8, if (obj.get("model")) |mv| jsonStr(mv) else ""),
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
