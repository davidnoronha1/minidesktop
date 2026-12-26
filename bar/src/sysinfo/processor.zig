//! The processor up close: how busy each core is, its clock, temperature, fan and boost.
//!
//! Linux has no event for any of these. Each core's load comes from the reading of /proc/stat
//! that `usage.zig` makes anyway; the rest is only read while watched.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Listener = @import("sysinfo.zig").Listener;
const sysfs = @import("sysfs.zig");
const usage = @import("usage.zig");

const cpus = "/sys/devices/system/cpu";
const hwmon = "/sys/class/hwmon";

pub const State = struct {
    cores: []const Core,
    /// Without boost. Null if the firmware doesn't say.
    base_mhz: ?u64 = null,
    /// The fastest any core can go as things are set now.
    max_mhz: ?u64 = null,
    boost: ?bool = null,
    celsius: ?f64 = null,
    fan_rpm: ?u64 = null,
    /// Like "balance_performance", or the governor's name where there is no such preference.
    profile: ?[]const u8 = null,
};

pub const Core = struct {
    /// How busy each of its threads is, in percent.
    threads: []const u16,
    /// Of its fastest thread.
    mhz: ?u64,
};

pub const Thread = struct { cpu: u32, times: usage.CpuTimes };

/// The `cpuN` lines of /proc/stat. Processors that are switched off have none.
pub fn parseThreads(arena: Allocator, stat: []const u8) ![]Thread {
    var threads: std.ArrayList(Thread) = .empty;
    var lines = std.mem.splitScalar(u8, stat, '\n');
    _ = lines.next(); // the total
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "cpu")) break;
        const end = std.mem.indexOfScalar(u8, line, ' ') orelse break;
        const cpu = std.fmt.parseInt(u32, line[3..end], 10) catch break;
        try threads.append(arena, .{ .cpu = cpu, .times = usage.parseTimes(line[end..]) orelse break });
    }
    return threads.items;
}

const Track = struct {
    times: usage.CpuTimes,
    /// The latest reading it was in; it is switched off if that isn't the last one.
    seen: u64,
    /// In percent, between the last two readings.
    used: u8 = 0,
};

pub const Monitor = struct {
    allocator: Allocator,
    io: std.Io,
    listener: Listener,
    watched: bool = false,
    /// By processor number.
    tracks: std.AutoArrayHashMapUnmanaged(u32, Track) = .empty,
    readings: u64 = 0,

    pub fn deinit(self: *Monitor) void {
        self.tracks.deinit(self.allocator);
    }

    /// Send `processor` now and with every reading, until turned off.
    pub fn watch(self: *Monitor, watched: bool) void {
        const started = watched and !self.watched;
        self.watched = watched;
        if (started) self.send();
    }

    /// Takes in /proc/stat, which `usage.Monitor` reads every 2 s (500 ms while watched).
    pub fn record(self: *Monitor, stat: []const u8) !void {
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        const threads = try parseThreads(arena.allocator(), stat);
        self.readings += 1;
        for (threads) |thread| {
            const track = try self.tracks.getOrPut(self.allocator, thread.cpu);
            if (track.found_existing) {
                const old = track.value_ptr.times;
                track.value_ptr.used = usage.share(thread.times.busy -| old.busy, thread.times.total -| old.total);
                track.value_ptr.times = thread.times;
                track.value_ptr.seen = self.readings;
            } else track.value_ptr.* = .{ .times = thread.times, .seen = self.readings };
        }
        if (self.watched) self.send();
    }

    fn send(self: *Monitor) void {
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        const state = self.current(arena.allocator()) catch return;
        self.listener.send(.{ .processor = state });
    }

    fn current(self: *Monitor, arena: Allocator) !State {
        const io = self.io;
        var state: State = .{ .cores = &.{} };
        var cores: std.AutoArrayHashMapUnmanaged([2]u64, struct { threads: std.ArrayList(u16) = .empty, mhz: ?u64 = null }) = .empty;
        for (self.tracks.keys(), self.tracks.values()) |cpu, track| {
            if (track.seen != self.readings) continue;
            const dir = try std.fmt.allocPrint(arena, cpus ++ "/cpu{d}", .{cpu});
            const core = try cores.getOrPutValue(arena, .{
                sysfs.number(arena, io, dir, "topology/physical_package_id") orelse 0,
                sysfs.number(arena, io, dir, "topology/core_id") orelse cpu,
            }, .{});
            try core.value_ptr.threads.append(arena, track.used);
            if (sysfs.number(arena, io, dir, "cpufreq/scaling_cur_freq")) |khz|
                core.value_ptr.mhz = @max(core.value_ptr.mhz orelse 0, khz / 1000);
            if (sysfs.number(arena, io, dir, "cpufreq/cpuinfo_max_freq")) |khz|
                state.max_mhz = @max(state.max_mhz orelse 0, khz / 1000);
        }
        const list = try arena.alloc(Core, cores.count());
        for (list, cores.values()) |*to, from| to.* = .{ .threads = from.threads.items, .mhz = from.mhz };
        state.cores = list;

        state.base_mhz = if (sysfs.number(arena, io, cpus, "cpu0/cpufreq/base_frequency")) |khz|
            khz / 1000
        else
            sysfs.number(arena, io, cpus, "cpu0/acpi_cppc/nominal_freq");
        // Intel's driver has the opposite switch.
        state.boost = if (sysfs.number(arena, io, cpus, "intel_pstate/no_turbo")) |off|
            off == 0
        else if (sysfs.number(arena, io, cpus, "cpufreq/boost")) |on|
            on != 0
        else
            null;
        state.profile = sysfs.text(arena, io, cpus, "cpu0/cpufreq/energy_performance_preference") orelse
            sysfs.text(arena, io, cpus, "cpu0/cpufreq/scaling_governor");
        if (sysfs.findDevice(arena, io, hwmon, isSensor)) |dir| {
            // The first is the whole package's.
            if (sysfs.number(arena, io, dir, "temp1_input")) |milli| state.celsius = @as(f64, @floatFromInt(milli)) / 1000;
        }
        if (sysfs.findDevice(arena, io, hwmon, hasFan)) |dir| state.fan_rpm = sysfs.number(arena, io, dir, "fan1_input");
        return state;
    }
};

/// The drivers for processors' own sensors: AMD, Intel, and most ARM boards.
fn isSensor(arena: Allocator, io: std.Io, path: []const u8) ?u32 {
    const name = sysfs.text(arena, io, path, "name") orelse return null;
    for ([_][]const u8{ "k10temp", "zenpower", "coretemp", "cpu_thermal" }) |known| {
        if (std.mem.eql(u8, name, known)) return 1;
    }
    return null;
}

/// Few drivers say which fan is the processor's; the ones that do list it first.
fn hasFan(arena: Allocator, io: std.Io, path: []const u8) ?u32 {
    const label = sysfs.text(arena, io, path, "fan1_label") orelse return null;
    return if (std.ascii.findIgnoreCase(label, "cpu") != null or std.ascii.findIgnoreCase(label, "processor") != null) 1 else null;
}
