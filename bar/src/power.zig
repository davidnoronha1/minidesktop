//! Battery details for the battery panel, read from sysfs when the panel asks.

const std = @import("std");
const Allocator = std.mem.Allocator;

const root = "/sys/class/power_supply";

pub const Info = struct {
    name: []const u8,
    model: ?[]const u8 = null,
    manufacturer: ?[]const u8 = null,
    technology: ?[]const u8 = null,
    status: ?[]const u8 = null,
    percent: ?u64 = null,
    /// Full charge as a share of the design capacity, in percent.
    health: ?f64 = null,
    full_wh: ?f64 = null,
    design_wh: ?f64 = null,
    watts: ?f64 = null,
    volts: ?f64 = null,
    /// Until empty when discharging, until full when charging.
    minutes: ?u64 = null,
    cycles: ?u64 = null,
    charge_limit: ?u64 = null,
    plugged_in: bool = false,
    profile: ?[]const u8 = null,
};

/// The raw values of one battery, in sysfs units (µAh or µWh, µA or µW, µV).
pub const Raw = struct {
    energy_now: ?u64 = null,
    energy_full: ?u64 = null,
    energy_full_design: ?u64 = null,
    power_now: ?u64 = null,
    charge_now: ?u64 = null,
    charge_full: ?u64 = null,
    charge_full_design: ?u64 = null,
    current_now: ?u64 = null,
    voltage_now: ?u64 = null,
    voltage_min_design: ?u64 = null,
};

fn micro(value: u64) f64 {
    return @as(f64, @floatFromInt(value)) / 1e6;
}

/// Fill in energy, power, health and time left. Firmware reports either energy (µWh, µW) or
/// charge (µAh, µA); charge is turned into Wh with the design voltage.
pub fn derive(info: *Info, raw: Raw) void {
    const design_volts = if (raw.voltage_min_design) |v| micro(v) else if (raw.voltage_now) |v| micro(v) else null;
    info.volts = if (raw.voltage_now) |v| micro(v) else null;

    const now = raw.energy_now orelse raw.charge_now;
    const full = raw.energy_full orelse raw.charge_full;
    const design = raw.energy_full_design orelse raw.charge_full_design;
    const rate = if (raw.energy_now != null) raw.power_now else raw.current_now;

    if (full) |f| {
        if (design) |d| {
            if (d > 0) info.health = micro(f) / micro(d) * 100;
        }
    }
    if (raw.energy_full != null) {
        info.full_wh = micro(raw.energy_full.?);
        if (raw.energy_full_design) |d| info.design_wh = micro(d);
    } else if (design_volts) |v| {
        if (raw.charge_full) |f| info.full_wh = micro(f) * v;
        if (raw.charge_full_design) |d| info.design_wh = micro(d) * v;
    }

    if (raw.power_now) |p| {
        info.watts = micro(p);
    } else if (raw.current_now) |i| {
        if (info.volts) |v| info.watts = micro(i) * v;
    }

    const r = rate orelse return;
    const n = now orelse return;
    const status = info.status orelse return;
    if (r == 0) return;
    const left = if (std.mem.eql(u8, status, "Discharging"))
        n
    else if (std.mem.eql(u8, status, "Charging"))
        (full orelse return) -| n
    else
        return;
    info.minutes = left * 60 / r;
}

fn readText(arena: Allocator, io: std.Io, dir: []const u8, file: []const u8) ?[]const u8 {
    const path = std.fs.path.join(arena, &.{ dir, file }) catch return null;
    const text = std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(256)) catch return null;
    const trimmed = std.mem.trim(u8, text, " \t\r\n");
    return if (trimmed.len > 0) trimmed else null;
}

fn readNumber(arena: Allocator, io: std.Io, dir: []const u8, file: []const u8) ?u64 {
    const text = readText(arena, io, dir, file) orelse return null;
    // Some firmware reports a negative current while discharging.
    const value = std.fmt.parseInt(i64, text, 10) catch return null;
    return @abs(value);
}

/// Every system battery (batteries of mice and the like have scope "Device" and are left to
/// the Bluetooth list). Everything returned lives in `arena`.
pub fn read(arena: Allocator, io: std.Io) ![]Info {
    var list: std.ArrayList(Info) = .empty;
    var dir = std.Io.Dir.openDirAbsolute(io, root, .{ .iterate = true }) catch return list.items;
    defer dir.close(io);

    var plugged_in = false;
    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        const path = try std.fs.path.join(arena, &.{ root, entry.name });
        const kind = readText(arena, io, path, "type") orelse continue;
        if (std.mem.eql(u8, kind, "Mains") or std.mem.startsWith(u8, kind, "USB")) {
            if (readNumber(arena, io, path, "online") == 1) plugged_in = true;
            continue;
        }
        if (!std.mem.eql(u8, kind, "Battery")) continue;
        if (readText(arena, io, path, "scope")) |scope| {
            if (std.mem.eql(u8, scope, "Device")) continue;
        }

        var info: Info = .{
            .name = try arena.dupe(u8, entry.name),
            .model = readText(arena, io, path, "model_name"),
            .manufacturer = readText(arena, io, path, "manufacturer"),
            .technology = readText(arena, io, path, "technology"),
            .status = readText(arena, io, path, "status"),
            .percent = readNumber(arena, io, path, "capacity"),
            .charge_limit = readNumber(arena, io, path, "charge_control_end_threshold"),
        };
        // 0 means the firmware doesn't count cycles.
        if (readNumber(arena, io, path, "cycle_count")) |n| {
            if (n > 0) info.cycles = n;
        }
        const raw: Raw = .{
            .energy_now = readNumber(arena, io, path, "energy_now"),
            .energy_full = readNumber(arena, io, path, "energy_full"),
            .energy_full_design = readNumber(arena, io, path, "energy_full_design"),
            .power_now = readNumber(arena, io, path, "power_now"),
            .charge_now = readNumber(arena, io, path, "charge_now"),
            .charge_full = readNumber(arena, io, path, "charge_full"),
            .charge_full_design = readNumber(arena, io, path, "charge_full_design"),
            .current_now = readNumber(arena, io, path, "current_now"),
            .voltage_now = readNumber(arena, io, path, "voltage_now"),
            .voltage_min_design = readNumber(arena, io, path, "voltage_min_design"),
        };
        derive(&info, raw);
        try list.append(arena, info);
    }

    const profile = readText(arena, io, "/sys/firmware/acpi", "platform_profile");
    for (list.items) |*info| {
        info.plugged_in = plugged_in;
        info.profile = profile;
    }
    return list.items;
}

test "derive computes health, power and time left from charge values" {
    var info: Info = .{ .name = "BAT1", .status = "Discharging" };
    derive(&info, .{
        .charge_now = 2_000_000,
        .charge_full = 4_000_000,
        .charge_full_design = 5_000_000,
        .current_now = 1_000_000,
        .voltage_now = 16_000_000,
        .voltage_min_design = 15_000_000,
    });
    try std.testing.expectApproxEqAbs(@as(f64, 80), info.health.?, 0.01);
    try std.testing.expectApproxEqAbs(@as(f64, 60), info.full_wh.?, 0.01);
    try std.testing.expectApproxEqAbs(@as(f64, 16), info.watts.?, 0.01);
    try std.testing.expectEqual(@as(?u64, 120), info.minutes);
}

test "derive gives no time left when full" {
    var info: Info = .{ .name = "BAT0", .status = "Full" };
    derive(&info, .{ .energy_now = 50, .energy_full = 50, .power_now = 0 });
    try std.testing.expectEqual(@as(?u64, null), info.minutes);
}
