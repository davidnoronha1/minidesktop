//! NVIDIA GPUs. The figures come from short runs of nvidia-smi: its library would hold about
//! 25 MB for as long as this runs, and has no event for memory use either. A run costs enough
//! that it is mostly done only while programs open or close the GPU.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c = std.c;
const linux = std.os.linux;
const spawn = @import("../spawn.zig");
const sysfs = @import("../sysfs.zig");
const wake = @import("../wake.zig");

/// Opened by every program that uses the GPU, and closed when it exits.
const gpu_nodes = [_][*:0]const u8{ "/dev/nvidia0", "/dev/nvidiactl" };
/// Ticks between queries while the GPU's users change; the history repeats in between.
const gpu_every = 2;
/// Ticks to go on querying after a change, since programs allocate memory after opening the GPU.
const gpu_busy_for = 5;
/// Ticks between queries otherwise, for running programs that grow or shrink.
const gpu_idle_every = 30;

pub const Totals = struct { used: u64, total: u64, busy: u8 };

/// `--query-gpu=memory.used,memory.total,utilization.gpu --format=csv,noheader,nounits`,
/// first GPU only. Memory is in MiB.
pub fn parseGpuQuery(text: []const u8) ?Totals {
    var it = std.mem.tokenizeAny(u8, text[0 .. std.mem.indexOfScalar(u8, text, '\n') orelse text.len], ", \r");
    const used = std.fmt.parseInt(u64, it.next() orelse return null, 10) catch return null;
    const total = std.fmt.parseInt(u64, it.next() orelse return null, 10) catch return null;
    // "[N/A]" on some GPUs.
    const busy = std.fmt.parseInt(u8, it.next() orelse "0", 10) catch 0;
    return .{ .used = used * 1024 * 1024, .total = total * 1024 * 1024, .busy = @min(busy, 100) };
}

/// VRAM bytes per process from `nvidia-smi pmon -c 1 -s m`, whose columns are
/// gpu, pid, type, fb (MiB), ... Unlike the query options it lists graphics processes too.
pub fn parsePmon(arena: Allocator, text: []const u8) !std.AutoArrayHashMapUnmanaged(u32, u64) {
    var map: std.AutoArrayHashMapUnmanaged(u32, u64) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "#")) continue;
        var it = std.mem.tokenizeScalar(u8, line, ' ');
        _ = it.next() orelse continue;
        const pid = std.fmt.parseInt(u32, it.next() orelse continue, 10) catch continue;
        _ = it.next() orelse continue;
        const mib = std.fmt.parseInt(u64, it.next() orelse continue, 10) catch continue;
        const entry = try map.getOrPutValue(arena, pid, 0);
        entry.value_ptr.* += mib * 1024 * 1024;
    }
    return map;
}

pub const Gpu = struct {
    allocator: Allocator,
    io: std.Io,
    /// Cleared when nvidia-smi can't be run or understood.
    present: bool = true,
    totals: ?Totals = null,
    opened: c_int,
    /// Query until this tick, because the GPU's users have changed.
    until: u64 = 0,
    /// Someone has just started looking, so don't wait for the next turn.
    wanted: bool = false,

    pub fn init(allocator: Allocator, io: std.Io) Gpu {
        var self: Gpu = .{ .allocator = allocator, .io = io, .opened = wake.inotify() };
        self.watchNodes();
        return self;
    }

    pub fn deinit(self: *Gpu) void {
        if (self.opened >= 0) _ = c.close(self.opened);
    }

    /// Called every sample; queries only when it is due. Null without a GPU.
    pub fn sample(self: *Gpu, tick: u64, watched: bool) ?Totals {
        if (self.due(tick, watched)) self.query();
        return self.totals;
    }

    /// VRAM bytes per process, in `arena`. Empty if there is no GPU to ask.
    pub fn processes(self: *Gpu, arena: Allocator) !std.AutoArrayHashMapUnmanaged(u32, u64) {
        if (!self.present or self.asleep()) return .empty;
        const text = spawn.runCapture(arena, self.io, &.{ "timeout", "5", "nvidia-smi", "pmon", "-c", "1", "-s", "m" }, 64 * 1024) catch return .empty;
        const map = try parsePmon(arena, text);
        self.ignoreOwnUse();
        return map;
    }

    fn due(self: *Gpu, tick: u64, watched: bool) bool {
        if (!self.present or self.asleep()) return false;
        if (wake.drain(self.opened)) self.until = tick + gpu_busy_for;
        defer self.wanted = false;
        if (self.wanted) return true;
        const every: u64 = if (tick < self.until or watched) gpu_every else gpu_idle_every;
        return tick % every == 0;
    }

    fn query(self: *Gpu) void {
        const text = spawn.runCapture(self.allocator, self.io, &.{
            "timeout",
            "5",
            "nvidia-smi",
            "--query-gpu=memory.used,memory.total,utilization.gpu",
            "--format=csv,noheader,nounits",
        }, 4096) catch {
            // One failure after it has worked may be passing; never having worked means no GPU.
            if (self.totals == null) self.present = false;
            return;
        };
        defer self.allocator.free(text);
        self.totals = parseGpuQuery(text);
        if (self.totals == null) self.present = false;
        self.ignoreOwnUse();
    }

    /// Laptops switch off a GPU that nothing uses, and asking it anything switches it on again.
    fn asleep(self: *Gpu) bool {
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const driver = "/sys/bus/pci/drivers/nvidia";
        const a = arena.allocator();
        var dir = std.Io.Dir.openDirAbsolute(self.io, driver, .{ .iterate = true }) catch return false;
        defer dir.close(self.io);
        var it = dir.iterate();
        while (it.next(self.io) catch null) |entry| {
            // The devices are links named by address, like 0000:01:00.0.
            if (std.mem.indexOfScalar(u8, entry.name, ':') == null) continue;
            const path = std.fs.path.join(a, &.{ driver, entry.name }) catch return false;
            const status = sysfs.text(a, self.io, path, "power/runtime_status") orelse continue;
            if (std.mem.eql(u8, status, "suspended")) return true;
        }
        return false;
    }

    fn watchNodes(self: *Gpu) void {
        for (gpu_nodes) |node| _ = wake.addWatch(self.opened, node, linux.IN.OPEN | linux.IN.CLOSE);
    }

    /// nvidia-smi opens the GPU too. After its first run, the files to watch are sure to exist.
    fn ignoreOwnUse(self: *Gpu) void {
        self.watchNodes();
        _ = wake.drain(self.opened);
    }
};

test "parseGpuQuery reads MiB and tolerates a missing utilisation" {
    const g = parseGpuQuery("759, 4096, 24\n").?;
    try std.testing.expectEqual(@as(u64, 759 * 1024 * 1024), g.used);
    try std.testing.expectEqual(@as(u8, 24), g.busy);
    try std.testing.expectEqual(@as(u8, 0), parseGpuQuery("1, 2, [N/A]").?.busy);
    try std.testing.expect(parseGpuQuery("NVIDIA-SMI has failed") == null);
}

test "parsePmon takes pid and framebuffer columns" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const map = try parsePmon(arena.allocator(),
        \\# gpu         pid   type     fb   ccpm    command
        \\    0        983     G    110      0    niri
        \\    0       1562   C+G     99      0    zed-editor
        \\    0          -     -      -      -    -
        \\
    );
    try std.testing.expectEqual(@as(usize, 2), map.count());
    try std.testing.expectEqual(@as(?u64, 110 * 1024 * 1024), map.get(983));
}
