//! Backlight, batteries and keyboard light: one thread that sleeps until the kernel reports a
//! change to one of them, then reads its files again.
//!
//! - The kernel announces device changes ("uevents") on a netlink socket: brightness, however it
//!   was changed; the charger; and the battery, when its firmware reports.
//! - A keyboard's light has no uevent. inotify notices programs writing it; keys handled by the
//!   firmware go unnoticed, so it is also read when someone starts looking at it.
//! - Power draw changes all the time without an event, so it is read on a timer, but only while
//!   someone is looking at it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c = std.c;
const linux = std.os.linux;
const Listener = @import("sysinfo.zig").Listener;
const backlight = @import("backlight.zig");
const keyboard = @import("keyboard.zig");
const power = @import("power.zig");
const wake = @import("wake.zig");

const watched_ms = 5_000;
/// Not all battery firmware reports every percent it loses.
const battery_ms = 60_000;
/// The kernel announces a battery change while still holding the figures from before it, for
/// up to a second.
const settle_ms = 1_500;
/// Without a netlink socket nothing is announced.
const deaf_ms = 5_000;

const Changes = struct {
    backlight: bool = false,
    power: bool = false,
    keyboard: bool = false,

    const all: Changes = .{ .backlight = true, .power = true, .keyboard = true };

    /// Note which device a raw uevent (NUL-separated `KEY=VALUE` entries) is about.
    fn add(self: *Changes, uevent: []const u8) void {
        var it = std.mem.splitScalar(u8, uevent, 0);
        while (it.next()) |entry| {
            if (std.mem.eql(u8, entry, "SUBSYSTEM=backlight")) self.backlight = true;
            if (std.mem.eql(u8, entry, "SUBSYSTEM=power_supply")) self.power = true;
            if (std.mem.eql(u8, entry, "SUBSYSTEM=leds")) self.keyboard = true;
        }
    }
};

pub const Watched = struct { power: bool = false, keyboard: bool = false };

/// The kernel's own announcements, group 1. -1 if unavailable, which poll() ignores.
fn openUevents() c_int {
    const fd = c.socket(linux.AF.NETLINK, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, linux.NETLINK.KOBJECT_UEVENT);
    if (fd < 0) return -1;
    const address: linux.sockaddr.nl = .{ .pid = 0, .groups = 1 };
    if (linux.errno(linux.bind(fd, @ptrCast(&address), @sizeOf(linux.sockaddr.nl))) != .SUCCESS) {
        _ = c.close(fd);
        return -1;
    }
    return fd;
}

pub const Watcher = struct {
    allocator: Allocator,
    io: std.Io,
    listener: Listener,
    keyboard: keyboard.Keyboard,
    wake: wake.Wake,
    uevents: c_int,
    inotify: c_int,
    watch_power: std.atomic.Value(bool) = .init(false),
    watch_keyboard: std.atomic.Value(bool) = .init(false),
    stopping: std.atomic.Value(bool) = .init(false),
    thread: std.Thread = undefined,

    pub fn start(allocator: Allocator, io: std.Io, listener: Listener) !*Watcher {
        const self = try allocator.create(Watcher);
        errdefer allocator.destroy(self);
        self.* = .{
            .allocator = allocator,
            .io = io,
            .listener = listener,
            .keyboard = .{ .allocator = allocator, .io = io, .listener = listener },
            .wake = try .init(),
            .uevents = openUevents(),
            .inotify = wake.inotify(),
        };
        errdefer self.close();
        self.thread = try std.Thread.spawn(.{}, runLoop, .{self});
        return self;
    }

    pub fn stop(self: *Watcher) void {
        self.stopping.store(true, .release);
        self.wake.signal();
        self.thread.join();
        self.close();
        self.allocator.destroy(self);
    }

    fn close(self: *Watcher) void {
        self.wake.deinit();
        for ([_]c_int{ self.uevents, self.inotify }) |fd| {
            if (fd >= 0) _ = c.close(fd);
        }
    }

    pub fn watch(self: *Watcher, watched: Watched) void {
        self.watch_power.store(watched.power, .release);
        self.watch_keyboard.store(watched.keyboard, .release);
        self.wake.signal();
    }

    /// Everything the kernel has announced so far.
    fn announced(self: *Watcher) Changes {
        var changes: Changes = .{};
        var buf: [8192]u8 = undefined;
        while (self.uevents >= 0) {
            const n = c.read(self.uevents, &buf, buf.len);
            if (n > 0) {
                changes.add(buf[0..@intCast(n)]);
                continue;
            }
            switch (c.errno(n)) {
                .INTR => {},
                // Announcements were lost, so any of them could have changed.
                .NOBUFS => changes = .all,
                else => break,
            }
        }
        return changes;
    }

    fn refresh(self: *Watcher, changes: Changes) void {
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        if (changes.backlight) self.listener.send(.{ .backlight = backlight.read(a, self.io) });
        if (changes.keyboard) {
            // Again each time: the keyboard's driver may have loaded since.
            if (keyboard.findDevice(a, self.io)) |dir| {
                if (std.fmt.allocPrintSentinel(a, "{s}/brightness", .{dir}, 0)) |path| {
                    _ = wake.addWatch(self.inotify, path, linux.IN.MODIFY);
                } else |_| {}
            }
            self.keyboard.refresh();
        }
        // Last: firmware can be slow to answer.
        if (changes.power) {
            if (power.read(a, self.io)) |list| self.listener.send(.{ .power = list }) else |_| {}
        }
    }

    fn runLoop(self: *Watcher) void {
        var fds = [_]std.posix.pollfd{ self.wake.pollfd(), wake.readable(self.uevents), wake.readable(self.inotify) };
        var settling = false;
        self.refresh(.all);
        while (true) {
            const timeout: c_int = if (settling)
                settle_ms
            else if (self.watch_power.load(.acquire))
                watched_ms
            else if (self.uevents < 0) deaf_ms else battery_ms;
            const ready = c.poll(&fds, fds.len, timeout);
            if (self.stopping.load(.acquire)) return;
            if (ready < 0) continue;
            if (ready == 0) {
                settling = false;
                self.refresh(if (self.uevents < 0) .all else .{ .power = true });
                continue;
            }
            var changes = self.announced();
            if (changes.power) settling = true;
            if (fds[0].revents != 0) {
                self.wake.clear();
                if (self.watch_power.load(.acquire)) changes.power = true;
                if (self.watch_keyboard.load(.acquire)) changes.keyboard = true;
            }
            if (fds[2].revents != 0 and wake.drain(self.inotify)) changes.keyboard = true;
            self.refresh(changes);
        }
    }
};

test "Changes.add picks out the subsystem" {
    var changes: Changes = .{};
    changes.add("change@/devices/pci/backlight/nvidia_0\x00ACTION=change\x00SUBSYSTEM=backlight\x00");
    try std.testing.expect(changes.backlight and !changes.power and !changes.keyboard);
    changes.add("change@/devices/pci/power_supply/BAT0\x00SUBSYSTEM=power_supply\x00");
    try std.testing.expect(changes.power and !changes.keyboard);
}
