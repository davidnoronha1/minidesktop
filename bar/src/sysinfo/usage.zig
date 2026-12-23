//! CPU, memory and VRAM use.
//!
//! The kernel keeps counters for CPU time and memory and has no event for them changing, so the
//! totals are sampled every 2 s (two small reads). VRAM comes from `vendor/nvidia.zig`. Processes are only scanned while watched.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Listener = @import("sysinfo.zig").Listener;
const spawn = @import("spawn.zig");
const sysfs = @import("sysfs.zig");
const groups_mod = @import("groups.zig");
const nvidia = @import("vendor/nvidia.zig");
const wake = @import("wake.zig");

pub const interval_ms = 2000;
pub const history_len = 60;
/// Rows per list of applications.
const top_count = 5;

pub const Now = struct {
    cpu: u8,
    mem: u8,
    vram: ?u8,
};

pub const Row = struct { name: []const u8, count: u32, value: f64 };
pub const Top = struct { cpu: []const Row, mem: []const Row, vram: []const Row };

pub const Totals = struct {
    mem_used: u64 = 0,
    mem_total: u64 = 0,
    vram_used: u64 = 0,
    vram_total: u64 = 0,
};

/// Percentages are oldest first, at most `points` of them covering `seconds`.
pub const Activity = struct {
    seconds: u32 = history_len * interval_ms / 1000,
    points: u32 = history_len,
    cores: u32,
    cpu: []const u16,
    mem: []const u16,
    vram: []const u16,
    gpu: []const u16,
    totals: Totals,
    /// Null until the first scan of processes is done.
    top: ?Top,
};

// ---------------------------------------------------------------------------
// /proc

pub const CpuTimes = struct { busy: u64, total: u64 };

/// The first line of /proc/stat. iowait counts as idle; guest time is already in user.
pub fn parseCpu(stat: []const u8) ?CpuTimes {
    var it = std.mem.tokenizeScalar(u8, stat[0 .. std.mem.indexOfScalar(u8, stat, '\n') orelse stat.len], ' ');
    if (!std.mem.eql(u8, it.next() orelse return null, "cpu")) return null;
    var total: u64 = 0;
    var idle: u64 = 0;
    var i: usize = 0;
    while (it.next()) |field| : (i += 1) {
        if (i == 8) break;
        const v = std.fmt.parseInt(u64, field, 10) catch return null;
        total += v;
        if (i == 3 or i == 4) idle += v;
    }
    return .{ .busy = total - idle, .total = total };
}

/// A `Key:  123 kB` line of meminfo or smaps_rollup, in bytes.
pub fn parseKb(text: []const u8, key: []const u8) ?u64 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, key)) continue;
        var it = std.mem.tokenizeScalar(u8, line[key.len..], ' ');
        return (std.fmt.parseInt(u64, it.next() orelse return null, 10) catch return null) * 1024;
    }
    return null;
}

pub const PidStat = struct { comm: []const u8, ppid: u32, ticks: u64, start: u64 };

/// /proc/PID/stat. The command name may itself contain spaces and parentheses.
pub fn parsePidStat(text: []const u8) ?PidStat {
    const open = std.mem.indexOfScalar(u8, text, '(') orelse return null;
    const close = std.mem.lastIndexOfScalar(u8, text, ')') orelse return null;
    if (close < open) return null;
    var it = std.mem.tokenizeScalar(u8, text[close + 1 ..], ' ');
    // Fields are numbered as in proc(5); the state after the name is field 3.
    var field: u32 = 3;
    var out: PidStat = .{ .comm = text[open + 1 .. close], .ppid = 0, .ticks = 0, .start = 0 };
    while (it.next()) |value| : (field += 1) {
        switch (field) {
            4 => out.ppid = std.fmt.parseInt(u32, value, 10) catch return null,
            14, 15 => out.ticks += std.fmt.parseInt(u64, value, 10) catch return null,
            22 => {
                out.start = std.fmt.parseInt(u64, value, 10) catch return null;
                return out;
            },
            else => {},
        }
    }
    return null;
}

const Memory = struct { resident: u64 = 0, bytes: u64 = 0, at: i64 = 0 };

/// Proportional memory is slow to get (the kernel walks the page tables), so a figure is kept
/// while the process stays about the same size.
const pss_max_age_ms = 30_000;

/// Proportional memory, which counts shared pages once across a group. Small processes and
/// other users' (unreadable) get the cheap figure: resident minus shared.
fn processMemory(io: std.Io, pid: u32, page_size: u64, previous: ?Memory, now: i64) Memory {
    var path_buf: [64]u8 = undefined;
    var buf: [2048]u8 = undefined;
    const statm = std.fmt.bufPrintSentinel(&path_buf, "/proc/{d}/statm", .{pid}, 0) catch return .{};
    const text = std.Io.Dir.cwd().readFile(io, statm, &buf) catch return .{};
    var it = std.mem.tokenizeAny(u8, text, " \n");
    _ = it.next();
    const resident = std.fmt.parseInt(u64, it.next() orelse return .{}, 10) catch return .{};
    const shared = std.fmt.parseInt(u64, it.next() orelse return .{}, 10) catch return .{};
    if (resident * page_size > 8 * 1024 * 1024) {
        if (previous) |old| {
            const changed = if (resident > old.resident) resident - old.resident else old.resident - resident;
            if (changed <= old.resident / 32 and now - old.at < pss_max_age_ms) return old;
        }
        const rollup = std.fmt.bufPrintSentinel(&path_buf, "/proc/{d}/smaps_rollup", .{pid}, 0) catch return .{};
        if (std.Io.Dir.cwd().readFile(io, rollup, &buf)) |smaps| {
            if (parseKb(smaps, "Pss:")) |pss| return .{ .resident = resident, .bytes = pss, .at = now };
        } else |_| {}
    }
    return .{ .resident = resident, .bytes = (resident -| shared) * page_size, .at = now };
}

// ---------------------------------------------------------------------------

const Sample = struct { cpu: u8, mem: u8, vram: u8, gpu: u8 };

const Seen = struct { start: u64, ticks: u64, memory: Memory = .{} };

/// An older list than this is not worth showing while the next scan runs.
const stale_ms = 30_000;
/// Shortest span CPU use is measured over.
const min_span_ms = 250;

fn share(part: u64, whole: u64) u8 {
    if (whole == 0) return 0;
    return @intCast(@min(100, (part * 100 + whole / 2) / whole));
}

pub const Monitor = struct {
    allocator: Allocator,
    io: std.Io,
    listener: Listener,
    cores: u32,

    watched: bool = false,
    /// When to sample next, and when to scan the processes if a scan is waiting.
    sample_at: i64,
    scan_at: ?i64 = null,

    gpu: nvidia.Gpu,
    tick: u64 = 0,

    history: [history_len]Sample = undefined,
    filled: usize = 0,
    next: usize = 0,
    totals: Totals = .{},
    last_cpu: ?CpuTimes = null,

    top: ?Top = null,
    top_arena: std.heap.ArenaAllocator,
    top_at: i64 = 0,
    /// What each process had used at the previous scan.
    seen: std.AutoArrayHashMapUnmanaged(u32, Seen) = .empty,
    seen_at: i64 = 0,

    pub fn init(allocator: Allocator, io: std.Io, listener: Listener) Monitor {
        return .{
            .allocator = allocator,
            .io = io,
            .listener = listener,
            .cores = @intCast(std.Thread.getCpuCount() catch 1),
            .sample_at = wake.milliseconds(io),
            .gpu = .init(allocator, io),
            .top_arena = .init(allocator),
        };
    }

    pub fn deinit(self: *Monitor) void {
        self.gpu.deinit();
        self.top_arena.deinit();
        self.seen.deinit(self.allocator);
    }

    /// Send `activity` now and with every sample, until turned off.
    pub fn watch(self: *Monitor, watched: bool, now: i64) void {
        const started = watched and !self.watched;
        self.watched = watched;
        if (!watched) self.scan_at = null;
        if (!started) return;
        self.gpu.wanted = true;
        // What there is, before the scan it takes to complete it.
        self.sendActivity();
        self.wantScan(now);
    }

    pub fn deadline(self: *const Monitor) i64 {
        return if (self.scan_at) |at| @min(at, self.sample_at) else self.sample_at;
    }

    pub fn step(self: *Monitor, _: []const std.posix.pollfd, now: i64) void {
        if (now >= self.sample_at) {
            self.sample();
            // Not one for each missed after the computer was busy or asleep.
            self.sample_at = @max(self.sample_at + interval_ms, now);
            if (self.watched) self.wantScan(now);
        }
        if (self.scan_at) |at| {
            if (now >= at) {
                self.scan_at = null;
                self.scanAndSend();
            }
        }
    }

    /// Scan as soon as there is a long enough span to measure CPU use over.
    fn wantScan(self: *Monitor, now: i64) void {
        // A stale baseline would average over however long the panel was closed.
        if (self.seen_at == 0 or now - self.seen_at > 10_000) self.baseline() catch return;
        self.scan_at = @max(now, self.seen_at + min_span_ms);
    }

    fn sample(self: *Monitor) void {
        var buf: [4096]u8 = undefined;
        var totals: Totals = .{};
        var out: Sample = .{ .cpu = 0, .mem = 0, .vram = 0, .gpu = 0 };

        if (std.Io.Dir.cwd().readFile(self.io, "/proc/stat", &buf)) |text| {
            if (parseCpu(text)) |now| {
                if (self.last_cpu) |last| out.cpu = share(now.busy -| last.busy, now.total -| last.total);
                self.last_cpu = now;
            }
        } else |_| {}
        if (std.Io.Dir.cwd().readFile(self.io, "/proc/meminfo", &buf)) |text| {
            totals.mem_total = parseKb(text, "MemTotal:") orelse 0;
            totals.mem_used = totals.mem_total -| (parseKb(text, "MemAvailable:") orelse 0);
            out.mem = share(totals.mem_used, totals.mem_total);
        } else |_| {}
        const figures = self.gpu.sample(self.tick, self.watched);
        self.tick += 1;
        if (figures) |gpu| {
            totals.vram_total = gpu.total;
            totals.vram_used = gpu.used;
            out.vram = share(gpu.used, gpu.total);
            out.gpu = gpu.busy;
        }

        self.totals = totals;
        self.history[self.next] = out;
        self.next = (self.next + 1) % history_len;
        self.filled = @min(self.filled + 1, history_len);
        self.listener.send(.{ .usage = .{
            .cpu = out.cpu,
            .mem = out.mem,
            .vram = if (totals.vram_total > 0) out.vram else null,
        } });
    }

    fn scanAndSend(self: *Monitor) void {
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        const top = self.scan(arena.allocator()) catch return arena.deinit();
        self.top_arena.deinit();
        self.top_arena = arena;
        self.top = top;
        self.top_at = wake.milliseconds(self.io);
        self.sendActivity();
    }

    fn sendActivity(self: *Monitor) void {
        // Wider than the figures need: std.json writes bytes as a string.
        var series: [4][history_len]u16 = undefined;
        const n = self.filled;
        for (0..n) |i| {
            const s = self.history[(self.next + history_len - n + i) % history_len];
            for (&series, [_]u8{ s.cpu, s.mem, s.vram, s.gpu }) |*values, value| values[i] = value;
        }
        self.listener.send(.{ .activity = .{
            .cores = self.cores,
            .cpu = series[0][0..n],
            .mem = series[1][0..n],
            .vram = series[2][0..n],
            .gpu = series[3][0..n],
            .totals = self.totals,
            .top = if (wake.milliseconds(self.io) - self.top_at < stale_ms) self.top else null,
        } });
    }

    /// Ticks only, to have something to measure CPU use against.
    fn baseline(self: *Monitor) !void {
        var dir = try std.Io.Dir.openDirAbsolute(self.io, "/proc", .{ .iterate = true });
        defer dir.close(self.io);
        var it = dir.iterate();
        while (it.next(self.io) catch null) |entry| {
            const pid = std.fmt.parseInt(u32, entry.name, 10) catch continue;
            var path_buf: [64]u8 = undefined;
            var buf: [2048]u8 = undefined;
            const path = try std.fmt.bufPrintSentinel(&path_buf, "/proc/{d}/stat", .{pid}, 0);
            const stat = parsePidStat(std.Io.Dir.cwd().readFile(self.io, path, &buf) catch continue) orelse continue;
            const old = try self.seen.getOrPut(self.allocator, pid);
            const memory = if (old.found_existing and old.value_ptr.start == stat.start) old.value_ptr.memory else Memory{};
            old.value_ptr.* = .{ .start = stat.start, .ticks = stat.ticks, .memory = memory };
        }
        self.seen_at = wake.milliseconds(self.io);
    }

    fn scan(self: *Monitor, arena: Allocator) !Top {
        const page_size: u64 = std.heap.pageSize();
        const vram_by_pid = try self.gpu.processes(arena);

        // Memory first: it takes longest, and the time counts towards the CPU measurement.
        var memory: std.AutoArrayHashMapUnmanaged(u32, Memory) = .empty;
        {
            var dir = try std.Io.Dir.openDirAbsolute(self.io, "/proc", .{ .iterate = true });
            defer dir.close(self.io);
            var it = dir.iterate();
            while (it.next(self.io) catch null) |entry| {
                const pid = std.fmt.parseInt(u32, entry.name, 10) catch continue;
                const previous = if (self.seen.get(pid)) |old| (if (old.memory.at > 0) old.memory else null) else null;
                try memory.put(arena, pid, processMemory(self.io, pid, page_size, previous, wake.milliseconds(self.io)));
            }
        }
        const now = wake.milliseconds(self.io);
        const elapsed = now - self.seen_at;

        var procs: std.ArrayList(groups_mod.Proc) = .empty;
        var usage: std.ArrayList(groups_mod.Usage) = .empty;
        var seen: std.AutoArrayHashMapUnmanaged(u32, Seen) = .empty;
        errdefer seen.deinit(self.allocator);

        var dir = try std.Io.Dir.openDirAbsolute(self.io, "/proc", .{ .iterate = true });
        defer dir.close(self.io);
        var it = dir.iterate();
        while (it.next(self.io) catch null) |entry| {
            const pid = std.fmt.parseInt(u32, entry.name, 10) catch continue;
            var path_buf: [64]u8 = undefined;
            var buf: [2048]u8 = undefined;
            const stat_path = try std.fmt.bufPrintSentinel(&path_buf, "/proc/{d}/stat", .{pid}, 0);
            const stat = parsePidStat(std.Io.Dir.cwd().readFile(self.io, stat_path, &buf) catch continue) orelse continue;
            const comm = try arena.dupe(u8, stat.comm);
            const cmd_path = try std.fmt.bufPrintSentinel(&path_buf, "/proc/{d}/cmdline", .{pid}, 0);
            const cmdline = try arena.dupe(u8, std.Io.Dir.cwd().readFile(self.io, cmd_path, &buf) catch "");

            const mem: Memory = memory.get(pid) orelse .{};
            try seen.put(self.allocator, pid, .{ .start = stat.start, .ticks = stat.ticks, .memory = mem });
            const used = if (self.seen.get(pid)) |old|
                (if (old.start == stat.start) stat.ticks -| old.ticks else stat.ticks)
            else
                stat.ticks;
            try procs.append(arena, .{ .pid = pid, .ppid = stat.ppid, .comm = comm, .cmdline = cmdline });
            try usage.append(arena, .{
                // Ticks are 1/100 s; as a share of every core over the elapsed time.
                .cpu = @as(f64, @floatFromInt(used)) * 1000 /
                    (@as(f64, @floatFromInt(elapsed)) * @as(f64, @floatFromInt(self.cores))),
                .mem = mem.bytes,
                .vram = vram_by_pid.get(pid) orelse 0,
            });
        }
        self.seen.deinit(self.allocator);
        self.seen = seen;
        seen = .empty;
        self.seen_at = now;

        const list = try groups_mod.group(arena, procs.items, usage.items);
        return .{
            .cpu = try largest(arena, list, .cpu),
            .mem = try largest(arena, list, .mem),
            .vram = try largest(arena, list, .vram),
        };
    }

    fn largest(arena: Allocator, list: []const groups_mod.Group, comptime what: enum { cpu, mem, vram }) ![]Row {
        var rows: std.ArrayList(Row) = .empty;
        for (list) |g| {
            const value: f64 = switch (what) {
                .cpu => g.usage.cpu,
                .mem => @floatFromInt(g.usage.mem),
                .vram => @floatFromInt(g.usage.vram),
            };
            if (value < @as(f64, if (what == .cpu) 0.05 else 1)) continue;
            try rows.append(arena, .{ .name = g.name, .count = g.count, .value = value });
        }
        std.mem.sort(Row, rows.items, {}, struct {
            fn more(_: void, a: Row, b: Row) bool {
                return a.value > b.value;
            }
        }.more);
        return rows.items[0..@min(rows.items.len, top_count)];
    }
};

test "parseCpu counts iowait as idle" {
    const t = parseCpu("cpu  10 0 20 60 10 0 0 0 5 0\ncpu0 1 2 3\n").?;
    try std.testing.expectEqual(@as(u64, 100), t.total);
    try std.testing.expectEqual(@as(u64, 30), t.busy);
}

test "parsePidStat copes with parentheses in the name" {
    const s = parsePidStat("42 (a) b)) S 7 1 1 0 -1 0 0 0 0 0 11 4 0 0 20 0 1 0 999 0 0").?;
    try std.testing.expectEqualStrings("a) b)", s.comm);
    try std.testing.expectEqual(@as(u32, 7), s.ppid);
    try std.testing.expectEqual(@as(u64, 15), s.ticks);
    try std.testing.expectEqual(@as(u64, 999), s.start);
}

test "parseKb finds a line" {
    try std.testing.expectEqual(@as(?u64, 2048), parseKb("MemTotal:  4 kB\nMemAvailable:    2 kB\n", "MemAvailable:"));
}
