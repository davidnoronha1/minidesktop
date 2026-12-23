//! Backlight, batteries and keyboard light: waits until the kernel reports a change to one of
//! them, then reads its files again.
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
    power: *power.Reader,
    uevents: c_int,
    inotify: c_int,
    watched: Watched = .{},
    /// A battery change was announced, and its figures are still to come.
    settling: bool = false,
    /// When to read without being told to. At first, at once.
    read_at: i64 = 0,
    started: bool = false,

    pub fn init(allocator: Allocator, io: std.Io, listener: Listener, reader: *power.Reader) Watcher {
        return .{
            .allocator = allocator,
            .io = io,
            .listener = listener,
            .keyboard = .{ .allocator = allocator, .io = io, .listener = listener },
            .power = reader,
            .uevents = openUevents(),
            .inotify = wake.inotify(),
        };
    }

    pub fn deinit(self: *Watcher) void {
        for ([_]c_int{ self.uevents, self.inotify }) |fd| {
            if (fd >= 0) _ = c.close(fd);
        }
    }

    pub fn watch(self: *Watcher, watched: Watched, now: i64) void {
        self.watched = watched;
        self.refresh(.{ .power = watched.power, .keyboard = watched.keyboard });
        self.schedule(now);
    }

    fn schedule(self: *Watcher, now: i64) void {
        self.read_at = now + @as(i64, if (self.settling)
            settle_ms
        else if (self.watched.power)
            watched_ms
        else if (self.uevents < 0) deaf_ms else battery_ms);
    }

    pub fn pollfds(self: *const Watcher) [2]std.posix.pollfd {
        return .{ wake.readable(self.uevents), wake.readable(self.inotify) };
    }

    pub fn deadline(self: *const Watcher) ?i64 {
        return self.read_at;
    }

    pub fn step(self: *Watcher, fds: []const std.posix.pollfd, now: i64) void {
        if (fds[0].revents != 0 or fds[1].revents != 0) {
            var changes = self.announced();
            if (changes.power) self.settling = true;
            if (fds[1].revents != 0 and wake.drain(self.inotify)) changes.keyboard = true;
            self.refresh(changes);
        } else if (now >= self.read_at) {
            self.settling = false;
            self.refresh(if (!self.started or self.uevents < 0) .all else .{ .power = true });
            self.started = true;
        } else return;
        self.schedule(now);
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
        if (changes.power) self.power.request();
    }
};

test "Changes.add picks out the subsystem" {
    var changes: Changes = .{};
    changes.add("change@/devices/pci/backlight/nvidia_0\x00ACTION=change\x00SUBSYSTEM=backlight\x00");
    try std.testing.expect(changes.backlight and !changes.power and !changes.keyboard);
    changes.add("change@/devices/pci/power_supply/BAT0\x00SUBSYSTEM=power_supply\x00");
    try std.testing.expect(changes.power and !changes.keyboard);
}
