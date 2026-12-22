//! CPU, memory and VRAM use. A thread samples the totals every 2 s and keeps two minutes of
//! them; processes are only scanned when the stats panel asks.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c = std.c;
const state_mod = @import("state.zig");
const groups_mod = @import("groups.zig");

pub const interval_ms = 2000;
pub const history_len = 60;
/// Rows per list in the panel.
const top_count = 5;

// ---------------------------------------------------------------------------
// NVIDIA management library, loaded at runtime. Without it there are no VRAM figures.

const NvProcess = extern struct { pid: c_uint, used: c_ulonglong, gpu_instance: c_uint, compute_instance: c_uint };
const NvMemory = extern struct { total: c_ulonglong, free: c_ulonglong, used: c_ulonglong };
const NvUtilization = extern struct { gpu: c_uint, memory: c_uint };
const NvDevice = *opaque {};

const Gpu = struct {
    lib: std.DynLib,
    device: NvDevice,
    memory_info: *const fn (NvDevice, *NvMemory) callconv(.c) c_int,
    utilization: *const fn (NvDevice, *NvUtilization) callconv(.c) c_int,
    graphics: ProcessesFn,
    compute: ProcessesFn,

    const ProcessesFn = *const fn (NvDevice, *c_uint, [*]NvProcess) callconv(.c) c_int;

    fn open() ?Gpu {
        var lib = std.DynLib.open("libnvidia-ml.so.1") catch return null;
        return load(&lib) orelse {
            lib.close();
            return null;
        };
    }

    fn load(lib: *std.DynLib) ?Gpu {
        const init = lib.lookup(*const fn () callconv(.c) c_int, "nvmlInit_v2") orelse return null;
        const handle = lib.lookup(*const fn (c_uint, *NvDevice) callconv(.c) c_int, "nvmlDeviceGetHandleByIndex_v2") orelse return null;
        if (init() != 0) return null;
        var device: NvDevice = undefined;
        if (handle(0, &device) != 0) return null;
        return .{
            .device = device,
            .memory_info = lib.lookup(@FieldType(Gpu, "memory_info"), "nvmlDeviceGetMemoryInfo") orelse return null,
            .utilization = lib.lookup(@FieldType(Gpu, "utilization"), "nvmlDeviceGetUtilizationRates") orelse return null,
            .graphics = lib.lookup(ProcessesFn, "nvmlDeviceGetGraphicsRunningProcesses_v3") orelse return null,
            .compute = lib.lookup(ProcessesFn, "nvmlDeviceGetComputeRunningProcesses_v3") orelse return null,
            .lib = lib.*,
        };
    }

    /// VRAM bytes per process. A process doing both graphics and compute is listed twice
    /// with the same figure.
    fn processes(self: *Gpu, arena: Allocator) !std.AutoArrayHashMapUnmanaged(u32, u64) {
        var map: std.AutoArrayHashMapUnmanaged(u32, u64) = .empty;
        for ([_]ProcessesFn{ self.graphics, self.compute }) |list| {
            var buf: [128]NvProcess = undefined;
            var count: c_uint = buf.len;
            if (list(self.device, &count, &buf) != 0) continue;
            for (buf[0..count]) |p| {
                if (p.used == std.math.maxInt(c_ulonglong)) continue;
                const entry = try map.getOrPutValue(arena, p.pid, 0);
                entry.value_ptr.* = @max(entry.value_ptr.*, p.used);
            }
        }
        return map;
    }
};

// ---------------------------------------------------------------------------
// /proc

fn readSmall(path: [*:0]const u8, buf: []u8) ?[]u8 {
    const fd = c.open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, @as(c.mode_t, 0));
    if (fd < 0) return null;
    defer _ = c.close(fd);
    var len: usize = 0;
    while (len < buf.len) {
        const n = c.read(fd, buf[len..].ptr, buf.len - len);
        if (n < 0) return null;
        if (n == 0) break;
        len += @intCast(n);
    }
    return buf[0..len];
}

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

/// Proportional memory, which counts shared pages once across a group. Small processes and
/// other users' (unreadable) get the cheap figure: resident minus shared.
fn processMemory(pid: u32, page_size: u64) u64 {
    var path_buf: [64]u8 = undefined;
    var buf: [2048]u8 = undefined;
    const statm = std.fmt.bufPrintSentinel(&path_buf, "/proc/{d}/statm", .{pid}, 0) catch return 0;
    const text = readSmall(statm, &buf) orelse return 0;
    var it = std.mem.tokenizeAny(u8, text, " \n");
    _ = it.next();
    const resident = std.fmt.parseInt(u64, it.next() orelse return 0, 10) catch return 0;
    const shared = std.fmt.parseInt(u64, it.next() orelse return 0, 10) catch return 0;
    if (resident * page_size > 8 * 1024 * 1024) {
        const rollup = std.fmt.bufPrintSentinel(&path_buf, "/proc/{d}/smaps_rollup", .{pid}, 0) catch return 0;
        if (readSmall(rollup, &buf)) |smaps| {
            if (parseKb(smaps, "Pss:")) |pss| return pss;
        }
    }
    return (resident -| shared) * page_size;
}

// ---------------------------------------------------------------------------

const Sample = struct { cpu: u8, mem: u8, vram: u8, gpu: u8 };

const Totals = struct {
    mem_used: u64 = 0,
    mem_total: u64 = 0,
    vram_used: u64 = 0,
    vram_total: u64 = 0,
};

const Ticks = struct { start: u64, ticks: u64 };

pub const Row = struct { name: []const u8, count: u32, value: f64 };

fn share(part: u64, whole: u64) u8 {
    if (whole == 0) return 0;
    return @intCast(@min(100, (part * 100 + whole / 2) / whole));
}

pub const Monitor = struct {
    allocator: Allocator,
    io: std.Io,
    store: *state_mod.Store,
    gpu: ?Gpu,
    cores: u32,

    thread: ?std.Thread = null,
    wake: [2]c_int = .{ -1, -1 },

    /// Guards the history and totals.
    mutex: std.Io.Mutex = .init,
    history: [history_len]Sample = undefined,
    filled: usize = 0,
    next: usize = 0,
    totals: Totals = .{},
    last_cpu: ?CpuTimes = null,

    /// CPU ticks of each process at the previous scan. HTTP server thread only.
    seen: std.AutoArrayHashMapUnmanaged(u32, Ticks) = .empty,
    seen_at: i64 = 0,

    pub fn start(allocator: Allocator, io: std.Io, store: *state_mod.Store) !*Monitor {
        const self = try allocator.create(Monitor);
        errdefer allocator.destroy(self);
        self.* = .{
            .allocator = allocator,
            .io = io,
            .store = store,
            .gpu = Gpu.open(),
            .cores = @intCast(std.Thread.getCpuCount() catch 1),
        };
        if (c.pipe(&self.wake) != 0) return error.PipeFailed;
        self.thread = try std.Thread.spawn(.{}, runLoop, .{self});
        return self;
    }

    pub fn stop(self: *Monitor) void {
        _ = c.write(self.wake[1], "x", 1);
        if (self.thread) |t| t.join();
        for (self.wake) |fd| _ = c.close(fd);
        self.seen.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    fn sample(self: *Monitor) void {
        var buf: [4096]u8 = undefined;
        var totals: Totals = .{};
        var out: Sample = .{ .cpu = 0, .mem = 0, .vram = 0, .gpu = 0 };

        if (readSmall("/proc/stat", &buf)) |text| {
            if (parseCpu(text)) |now| {
                if (self.last_cpu) |last| out.cpu = share(now.busy -| last.busy, now.total -| last.total);
                self.last_cpu = now;
            }
        }
        if (readSmall("/proc/meminfo", &buf)) |text| {
            totals.mem_total = parseKb(text, "MemTotal:") orelse 0;
            totals.mem_used = totals.mem_total -| (parseKb(text, "MemAvailable:") orelse 0);
            out.mem = share(totals.mem_used, totals.mem_total);
        }
        if (self.gpu) |*gpu| {
            var memory: NvMemory = undefined;
            if (gpu.memory_info(gpu.device, &memory) == 0) {
                totals.vram_total = memory.total;
                totals.vram_used = memory.used;
                out.vram = share(memory.used, memory.total);
            }
            var util: NvUtilization = undefined;
            if (gpu.utilization(gpu.device, &util) == 0) out.gpu = @intCast(@min(util.gpu, 100));
        }

        {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            self.totals = totals;
            self.history[self.next] = out;
            self.next = (self.next + 1) % history_len;
            self.filled = @min(self.filled + 1, history_len);
        }
        self.store.setSystem(.{
            .cpu = out.cpu,
            .mem = out.mem,
            .vram = if (totals.vram_total > 0) out.vram else null,
        }) catch {};
    }

    fn runLoop(self: *Monitor) void {
        var fds = [1]std.posix.pollfd{.{ .fd = self.wake[0], .events = std.posix.POLL.IN, .revents = 0 }};
        while (true) {
            self.sample();
            if (c.poll(&fds, fds.len, interval_ms) > 0) return;
        }
    }

    /// The panel's data: history (oldest first), totals and the largest groups of processes.
    /// `cpu` is null on the first request, which has nothing to compare against.
    pub fn statsJson(self: *Monitor, arena: Allocator) ![]u8 {
        var cpu: [history_len]u8 = undefined;
        var mem: [history_len]u8 = undefined;
        var vram: [history_len]u8 = undefined;
        var gpu_busy: [history_len]u8 = undefined;
        var n: usize = 0;
        var totals: Totals = undefined;
        {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            totals = self.totals;
            n = self.filled;
            for (0..n) |i| {
                const s = self.history[(self.next + history_len - n + i) % history_len];
                cpu[i] = s.cpu;
                mem[i] = s.mem;
                vram[i] = s.vram;
                gpu_busy[i] = s.gpu;
            }
        }
        const top = try self.scan(arena);
        // std.json writes a []u8 as a string, so widen the series.
        return std.json.Stringify.valueAlloc(arena, .{
            .seconds = history_len * interval_ms / 1000,
            .points = history_len,
            .cores = self.cores,
            .cpu = try widen(arena, cpu[0..n]),
            .mem = try widen(arena, mem[0..n]),
            .vram = try widen(arena, vram[0..n]),
            .gpu = try widen(arena, gpu_busy[0..n]),
            .totals = totals,
            .top = top,
        }, .{});
    }

    fn widen(arena: Allocator, values: []const u8) ![]u16 {
        const out = try arena.alloc(u16, values.len);
        for (values, out) |v, *o| o.* = v;
        return out;
    }

    const Top = struct { cpu: ?[]Row, mem: []Row, vram: []Row };

    fn scan(self: *Monitor, arena: Allocator) !Top {
        const now = std.Io.Timestamp.now(self.io, .awake).toMilliseconds();
        const elapsed = now - self.seen_at;
        // A stale baseline would average over however long the panel was closed.
        const compare = self.seen_at != 0 and elapsed > 200 and elapsed < 10_000;
        const page_size: u64 = std.heap.pageSize();
        const vram_by_pid = if (self.gpu) |*gpu| try gpu.processes(arena) else std.AutoArrayHashMapUnmanaged(u32, u64).empty;

        var procs: std.ArrayList(groups_mod.Proc) = .empty;
        var usage: std.ArrayList(groups_mod.Usage) = .empty;
        var seen: std.AutoArrayHashMapUnmanaged(u32, Ticks) = .empty;
        errdefer seen.deinit(self.allocator);

        var dir = try std.Io.Dir.openDirAbsolute(self.io, "/proc", .{ .iterate = true });
        defer dir.close(self.io);
        var it = dir.iterate();
        while (it.next(self.io) catch null) |entry| {
            const pid = std.fmt.parseInt(u32, entry.name, 10) catch continue;
            var path_buf: [64]u8 = undefined;
            var buf: [2048]u8 = undefined;
            const stat_path = try std.fmt.bufPrintSentinel(&path_buf, "/proc/{d}/stat", .{pid}, 0);
            const stat = parsePidStat(readSmall(stat_path, &buf) orelse continue) orelse continue;
            const comm = try arena.dupe(u8, stat.comm);
            const cmd_path = try std.fmt.bufPrintSentinel(&path_buf, "/proc/{d}/cmdline", .{pid}, 0);
            const cmdline = try arena.dupe(u8, readSmall(cmd_path, &buf) orelse "");

            try seen.put(self.allocator, pid, .{ .start = stat.start, .ticks = stat.ticks });
            var used: u64 = 0;
            if (compare) {
                if (self.seen.get(pid)) |old| {
                    if (old.start == stat.start) used = stat.ticks -| old.ticks;
                } else used = stat.ticks;
            }
            try procs.append(arena, .{ .pid = pid, .ppid = stat.ppid, .comm = comm, .cmdline = cmdline });
            try usage.append(arena, .{
                // Ticks are 1/100 s; as a share of every core over the elapsed time.
                .cpu = if (compare) @as(f64, @floatFromInt(used)) * 1000 /
                    (@as(f64, @floatFromInt(elapsed)) * @as(f64, @floatFromInt(self.cores))) else 0,
                .mem = processMemory(pid, page_size),
                .vram = vram_by_pid.get(pid) orelse 0,
            });
        }
        self.seen.deinit(self.allocator);
        self.seen = seen;
        seen = .empty;
        self.seen_at = now;

        const list = try groups_mod.group(arena, procs.items, usage.items);
        return .{
            .cpu = if (compare) try largest(arena, list, .cpu) else null,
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
