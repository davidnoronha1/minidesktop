//! What the brightness panel shows besides the slider: the built-in screen, as niri and
//! `edid-decode` describe it, and the ASUS keyboard backlight. Read when the panel opens.

const std = @import("std");
const Allocator = std.mem.Allocator;
const state_mod = @import("state.zig");
const spawn_mod = @import("spawn.zig");
const backlight = @import("backlight.zig");

const keyboard_name = "asus::kbd_backlight";
const keyboard_dir = "/sys/class/leds/" ++ keyboard_name;
/// Root's alone unless the udev rule in `udev/` is installed.
const rgb_path = keyboard_dir ++ "/kbd_rgb_mode";

/// The firmware's effect numbers.
pub const Effect = enum(u8) { static = 0, breathing = 1, cycle = 2, strobe = 3 };

const Output = struct {
    name: []const u8,
    physical_size: ?[2]u32 = null,
    modes: []const struct { width: u32, height: u32, refresh_rate: u32 } = &.{},
    current_mode: ?usize = null,
    vrr_supported: bool = false,
    vrr_enabled: bool = false,
    logical: ?struct { scale: f64 } = null,
};

/// The built-in screen from `niri msg --json outputs`, else any.
pub fn parseOutputs(arena: Allocator, json: []const u8) !?state_mod.Screen {
    const outputs = try std.json.parseFromSliceLeaky(std.json.ArrayHashMap(Output), arena, json, .{ .ignore_unknown_fields = true });
    var chosen: ?Output = null;
    for (outputs.map.values()) |output| {
        if (chosen == null or std.mem.startsWith(u8, output.name, "eDP")) chosen = output;
    }
    const output = chosen orelse return null;
    var screen: state_mod.Screen = .{ .output = output.name, .vrr_supported = output.vrr_supported, .vrr = output.vrr_enabled };
    if (output.logical) |logical| screen.scale = logical.scale;
    if (output.current_mode) |index| {
        if (index < output.modes.len) {
            const mode = output.modes[index];
            screen.width = mode.width;
            screen.height = mode.height;
            screen.hertz = @as(f64, @floatFromInt(mode.refresh_rate)) / 1000;
        }
    }
    if (output.physical_size) |size| {
        const mm = std.math.hypot(@as(f64, @floatFromInt(size[0])), @as(f64, @floatFromInt(size[1])));
        if (mm > 0) {
            screen.inches = mm / 25.4;
            if (screen.width) |w| {
                const pixels = std.math.hypot(@as(f64, @floatFromInt(w)), @as(f64, @floatFromInt(screen.height.?)));
                screen.ppi = pixels / (mm / 25.4);
            }
        }
    }
    return screen;
}

/// "  Red  : 0.5898, 0.3496"
fn chromaticity(line: []const u8) ?[2]f64 {
    const colon = std.mem.indexOfScalar(u8, line, ':') orelse return null;
    var parts = std.mem.tokenizeAny(u8, line[colon + 1 ..], ", ");
    const x = std.fmt.parseFloat(f64, parts.next() orelse return null) catch return null;
    const y = std.fmt.parseFloat(f64, parts.next() orelse return null) catch return null;
    return .{ x, y };
}

fn area(r: [2]f64, g: [2]f64, b: [2]f64) f64 {
    return @abs(r[0] * (g[1] - b[1]) + g[0] * (b[1] - r[1]) + b[0] * (r[1] - g[1])) / 2;
}

/// Add what `edid-decode` says: the panel's name, gamma and primaries.
pub fn addEdid(screen: *state_mod.Screen, text: []const u8) void {
    var primaries: [3]?[2]f64 = .{ null, null, null };
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (std.mem.startsWith(u8, line, "Gamma:")) {
            screen.gamma = std.fmt.parseFloat(f64, std.mem.trim(u8, line["Gamma:".len..], " ")) catch null;
        } else if (std.mem.startsWith(u8, line, "Alphanumeric Data String:") or std.mem.startsWith(u8, line, "Display Product Name:")) {
            // The last such string is the panel's part number.
            screen.panel = std.mem.trim(u8, line[std.mem.indexOfScalar(u8, line, ':').? + 1 ..], " '");
        } else for ([_][]const u8{ "Red ", "Green:", "Blue " }, &primaries) |prefix, *primary| {
            if (std.mem.startsWith(u8, line, prefix)) primary.* = chromaticity(line);
        }
    }
    const r = primaries[0] orelse return;
    const g = primaries[1] orelse return;
    const b = primaries[2] orelse return;
    const srgb = area(.{ 0.64, 0.33 }, .{ 0.30, 0.60 }, .{ 0.15, 0.06 });
    screen.srgb = @intFromFloat(@round(std.math.clamp(area(r, g, b) / srgb * 100, 0, 200)));
}

pub const Display = struct {
    allocator: Allocator,
    io: std.Io,
    store: *state_mod.Store,
    mutex: std.Io.Mutex = .init,
    /// The keyboard can't be asked for these, so they are what was last chosen here.
    effect: ?Effect = null,
    color: u24 = 0xffffff,

    fn number(self: *Display, arena: Allocator, path: []const u8) ?u64 {
        const text = std.Io.Dir.cwd().readFileAlloc(self.io, path, arena, .limited(64)) catch return null;
        return backlight.parseU64Text(text);
    }

    fn readScreen(self: *Display, arena: Allocator) !?state_mod.Screen {
        const json = try spawn_mod.runCapture(arena, self.io, &.{ "niri", "msg", "--json", "outputs" }, 256 * 1024);
        var screen = try parseOutputs(arena, json) orelse return null;

        var dir = try std.Io.Dir.openDirAbsolute(self.io, "/sys/class/drm", .{ .iterate = true });
        defer dir.close(self.io);
        var it = dir.iterate();
        while (try it.next(self.io)) |entry| {
            // "card1-eDP-1"
            const dash = std.mem.indexOfScalar(u8, entry.name, '-') orelse continue;
            if (!std.mem.eql(u8, entry.name[dash + 1 ..], screen.output)) continue;
            const path = try std.fmt.allocPrint(arena, "/sys/class/drm/{s}/edid", .{entry.name});
            const text = spawn_mod.runCapture(arena, self.io, &.{ "edid-decode", path }, 256 * 1024) catch break;
            addEdid(&screen, text);
            break;
        }
        if (backlight.findDevice(arena, self.io)) |device| {
            screen.driver = std.fs.path.basename(device);
            screen.level = self.number(arena, try std.fs.path.join(arena, &.{ device, "brightness" }));
            screen.levels = self.number(arena, try std.fs.path.join(arena, &.{ device, "max_brightness" }));
        }
        return screen;
    }

    fn readKeyboard(self: *Display, arena: Allocator) ?state_mod.Keyboard {
        return .{
            .level = self.number(arena, keyboard_dir ++ "/brightness") orelse return null,
            .max = self.number(arena, keyboard_dir ++ "/max_brightness") orelse return null,
            .rgb = if (std.c.access(rgb_path, std.c.F_OK) != 0) .none else if (std.c.access(rgb_path, std.c.W_OK) != 0) .locked else .ready,
            .effect = if (self.effect) |e| @tagName(e) else null,
            .color = self.color,
        };
    }

    pub fn refresh(self: *Display) void {
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.store.setDisplay(.{
            .screen = self.readScreen(a) catch null,
            .keyboard = self.readKeyboard(a),
        }) catch {};
    }

    pub fn setKeyboardLevel(self: *Display, level: i32) void {
        var buf: [8]u8 = undefined;
        const value = std.fmt.bufPrint(&buf, "{d}", .{std.math.clamp(level, 0, 3)}) catch return;
        const out = spawn_mod.runCapture(self.allocator, self.io, &.{ "brightnessctl", "-d", keyboard_name, "set", value }, 4096) catch return;
        self.allocator.free(out);
        self.refresh();
    }

    pub fn setEffect(self: *Display, effect: Effect, color: u24) void {
        {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            var buf: [32]u8 = undefined;
            // "cmd mode red green blue speed"; cmd 1 has the firmware remember it.
            const line = std.fmt.bufPrint(&buf, "1 {d} {d} {d} {d} 1", .{
                @backingInt(effect), color >> 16, (color >> 8) & 0xff, color & 0xff,
            }) catch return;
            const fd = std.c.open(rgb_path, .{ .ACCMODE = .WRONLY }, @as(std.c.mode_t, 0));
            if (fd < 0) return;
            defer _ = std.c.close(fd);
            if (std.c.write(fd, line.ptr, line.len) != line.len) return;
            self.effect = effect;
            self.color = color;
        }
        self.refresh();
    }
};

test "parseOutputs prefers the built-in screen and addEdid adds the panel" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var screen = (try parseOutputs(arena.allocator(),
        \\{"DP-1":{"name":"DP-1"},"eDP-1":{"name":"eDP-1","physical_size":[340,190],
        \\"modes":[{"width":1920,"height":1080,"refresh_rate":144003}],"current_mode":0,"logical":{"scale":1.0}}}
    )).?;
    try std.testing.expectEqualStrings("eDP-1", screen.output);
    try std.testing.expectApproxEqAbs(@as(f64, 15.3), screen.inches.?, 0.05);
    try std.testing.expectApproxEqAbs(@as(f64, 144), screen.ppi.?, 0.5);
    addEdid(&screen,
        \\    Gamma: 2.20
        \\    Red  : 0.5898, 0.3496
        \\    Green: 0.3300, 0.5546
        \\    Blue : 0.1533, 0.1191
        \\    Alphanumeric Data String: 'N156HME-GAK'
    );
    try std.testing.expectEqualStrings("N156HME-GAK", screen.panel.?);
    try std.testing.expectEqual(@as(?u8, 67), screen.srgb);
}
