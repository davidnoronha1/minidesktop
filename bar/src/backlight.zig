const std = @import("std");
const Allocator = std.mem.Allocator;
const c = std.c;
const state_mod = @import("state.zig");
const spawn_mod = @import("spawn.zig");

const backlight_root = "/sys/class/backlight";

pub fn calcPercent(brightness: u64, max_brightness: u64) ?u32 {
    if (max_brightness == 0) return null;
    const pct = (brightness * 100 + max_brightness / 2) / max_brightness;
    return @intCast(@min(pct, 100));
}

pub fn parseU64Text(text: []const u8) ?u64 {
    const trimmed = std.mem.trim(u8, text, " \t\r\n");
    return std.fmt.parseInt(u64, trimmed, 10) catch null;
}

/// True if a raw netlink uevent payload (NUL-separated `KEY=VALUE` entries) is for backlight.
pub fn isBacklightUevent(payload: []const u8) bool {
    var it = std.mem.splitScalar(u8, payload, 0);
    while (it.next()) |entry| {
        if (std.mem.eql(u8, entry, "SUBSYSTEM=backlight")) return true;
    }
    return false;
}

fn findBacklightDevice(allocator: Allocator, io: std.Io) ?[]u8 {
    var dir = std.Io.Dir.openDirAbsolute(io, backlight_root, .{ .iterate = true }) catch return null;
    defer dir.close(io);

    var first: ?[]u8 = null;
    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        if (entry.name.len == 0 or entry.name[0] == '.') continue;
        if (std.mem.eql(u8, entry.name, "intel_backlight") or
            std.mem.eql(u8, entry.name, "amdgpu_bl0"))
        {
            if (first) |f| allocator.free(f);
            return std.fs.path.join(allocator, &.{ backlight_root, entry.name }) catch null;
        }
        if (first == null) {
            first = std.fs.path.join(allocator, &.{ backlight_root, entry.name }) catch null;
        }
    }
    return first;
}

pub fn readPercentFromDir(allocator: Allocator, io: std.Io, dev_dir: []const u8) ?u32 {
    const cur_path = std.fs.path.join(allocator, &.{ dev_dir, "brightness" }) catch return null;
    defer allocator.free(cur_path);
    const max_path = std.fs.path.join(allocator, &.{ dev_dir, "max_brightness" }) catch return null;
    defer allocator.free(max_path);

    const cur_text = std.Io.Dir.cwd().readFileAlloc(io, cur_path, allocator, .limited(64)) catch return null;
    defer allocator.free(cur_text);
    const max_text = std.Io.Dir.cwd().readFileAlloc(io, max_path, allocator, .limited(64)) catch return null;
    defer allocator.free(max_text);

    const cur = parseU64Text(cur_text) orelse return null;
    const max = parseU64Text(max_text) orelse return null;
    return calcPercent(cur, max);
}

pub fn stepBrightness(allocator: Allocator, delta: i32) void {
    if (delta == 0) return;
    const step = if (delta > 0) "+5%" else "5%-";
    spawn_mod.spawnDetached(allocator, &.{ "brightnessctl", "-c", "backlight", "set", step }) catch {};
}

/// From the panel's slider. 1% at least, so the screen can't be turned black.
pub fn setBrightness(allocator: Allocator, percent: i32) void {
    var buf: [8]u8 = undefined;
    const value = std.fmt.bufPrint(&buf, "{d}%", .{std.math.clamp(percent, 1, 100)}) catch return;
    spawn_mod.spawnDetached(allocator, &.{ "brightnessctl", "-c", "backlight", "set", value }) catch {};
}

// --- Linux NETLINK_KOBJECT_UEVENT ---

const AF_NETLINK: c_uint = 16;
const SOCK_DGRAM: c_uint = 2;
const NETLINK_KOBJECT_UEVENT: c_int = 15;

const SockaddrNl = extern struct {
    nl_family: u16,
    nl_pad: u16 = 0,
    nl_pid: u32 = 0,
    nl_groups: u32 = 1, // kernel uevents
};

extern "c" fn bind(fd: c_int, addr: *const SockaddrNl, addrlen: c.socklen_t) c_int;

fn openNetlinkUevent() ?c_int {
    const fd = c.socket(AF_NETLINK, SOCK_DGRAM, NETLINK_KOBJECT_UEVENT);
    if (fd < 0) return null;
    const addr: SockaddrNl = .{
        .nl_family = AF_NETLINK,
        .nl_groups = 1,
    };
    if (bind(fd, &addr, @sizeOf(SockaddrNl)) < 0) {
        _ = c.close(fd);
        return null;
    }
    return fd;
}

pub const Watcher = struct {
    allocator: Allocator,
    io: std.Io,
    store: *state_mod.Store,
    dev_dir: ?[]u8 = null,
    stopping: std.atomic.Value(bool) = .init(false),
    /// stop() writes to this pipe: a netlink socket can't be woken with shutdown().
    wake: [2]c_int = .{ -1, -1 },
    child_pid: std.atomic.Value(c.pid_t) = .init(-1),
    thread: ?std.Thread = null,

    pub fn start(allocator: Allocator, io: std.Io, store: *state_mod.Store) !*Watcher {
        const self = try allocator.create(Watcher);
        errdefer allocator.destroy(self);
        self.* = .{
            .allocator = allocator,
            .io = io,
            .store = store,
            .dev_dir = findBacklightDevice(allocator, io),
        };
        if (self.dev_dir == null) {
            store.setBacklight(null) catch {};
            return self;
        }
        if (c.pipe(&self.wake) != 0) return error.PipeFailed;
        self.thread = try std.Thread.spawn(.{}, runLoop, .{self});
        return self;
    }

    pub fn stop(self: *Watcher) void {
        self.stopping.store(true, .release);
        if (self.wake[1] >= 0) _ = c.write(self.wake[1], "x", 1);
        const pid = self.child_pid.load(.acquire);
        if (pid > 0) _ = c.kill(pid, .TERM);
        if (self.thread) |t| {
            t.join();
            self.thread = null;
        }
        for (self.wake) |fd| {
            if (fd >= 0) _ = c.close(fd);
        }
        if (self.dev_dir) |d| self.allocator.free(d);
        self.allocator.destroy(self);
    }

    fn refresh(self: *Watcher) void {
        const dir = self.dev_dir orelse return;
        if (readPercentFromDir(self.allocator, self.io, dir)) |pct| {
            self.store.setBacklight(.{ .percent = pct }) catch {};
        } else {
            self.store.setBacklight(null) catch {};
        }
    }

    fn runLoop(self: *Watcher) void {
        self.refresh();

        if (openNetlinkUevent()) |fd| {
            defer _ = c.close(fd);
            var buf: [4096]u8 = undefined;
            var fds = [2]std.posix.pollfd{
                .{ .fd = fd, .events = std.posix.POLL.IN, .revents = 0 },
                .{ .fd = self.wake[0], .events = std.posix.POLL.IN, .revents = 0 },
            };
            while (!self.stopping.load(.acquire)) {
                if (c.poll(&fds, fds.len, -1) < 0) continue;
                if (fds[1].revents != 0) break;
                const n = c.read(fd, &buf, buf.len);
                if (n < 0) {
                    if (c.errno(n) == .INTR) continue;
                    break;
                }
                if (n == 0) break;
                if (isBacklightUevent(buf[0..@intCast(n)])) {
                    self.refresh();
                }
            }
            return;
        }

        // Fallback: udevadm monitor --udev --subsystem-match=backlight
        var child = std.process.spawn(self.io, .{
            .argv = &.{ "udevadm", "monitor", "--udev", "--subsystem-match=backlight" },
            .stdin = .ignore,
            .stdout = .pipe,
            .stderr = .ignore,
        }) catch return;
        if (child.id) |id| self.child_pid.store(id, .release);
        defer {
            self.child_pid.store(-1, .release);
            if (self.stopping.load(.acquire)) {
                child.kill(self.io);
            } else {
                _ = child.wait(self.io) catch {};
            }
        }
        const stdout = child.stdout orelse return;
        var buf: [4096]u8 = undefined;
        while (!self.stopping.load(.acquire)) {
            const n = c.read(stdout.handle, &buf, buf.len);
            if (n < 0) {
                if (c.errno(n) == .INTR) continue;
                break;
            }
            if (n == 0) break;
            if (std.mem.indexOf(u8, buf[0..@intCast(n)], "backlight") != null) {
                self.refresh();
            }
        }
    }
};

test "calcPercent rounds and clamps" {
    try std.testing.expectEqual(@as(u32, 0), calcPercent(0, 100).?);
    try std.testing.expectEqual(@as(u32, 50), calcPercent(50, 100).?);
    try std.testing.expectEqual(@as(u32, 100), calcPercent(150, 100).?);
    try std.testing.expect(calcPercent(10, 0) == null);
    try std.testing.expectEqual(@as(u32, 33), calcPercent(85, 255).?);
}

test "isBacklightUevent detects SUBSYSTEM=backlight" {
    const ev = "change@/devices/pci/backlight/nvidia_0\x00ACTION=change\x00SUBSYSTEM=backlight\x00";
    try std.testing.expect(isBacklightUevent(ev));
    const other = "change@/devices/pci/power_supply/BAT0\x00SUBSYSTEM=power_supply\x00";
    try std.testing.expect(!isBacklightUevent(other));
}
