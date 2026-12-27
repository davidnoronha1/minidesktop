//! GPU mode switching on ASUS laptops (`asus-nb-wmi`):
//!   - `gpu_mux_mode`: `0` = NVIDIA only (MUX to dGPU, requires reboot), `1` = Hybrid (MUX to iGPU)
//!   - `dgpu_disable`: `0` = dGPU enabled, `1` = dGPU disabled (Integrated / Eco)
//!
//! Files are root-owned by default unless `bar/udev/99-md-bar-gpu.rules` is installed.

const std = @import("std");
const Allocator = std.mem.Allocator;
const aerogel = @import("aerogel");
const Listener = @import("../sysinfo.zig").Listener;
const sysfs = @import("../sysfs.zig");

const sysfs_dir = "/sys/devices/platform/asus-nb-wmi";
const drm_dir = "/sys/class/drm";

pub const Mode = enum { integrated, hybrid, nvidia };
pub const Access = enum { none, locked, ready };

pub const State = struct {
    /// Configured mode read from sysfs (reflects a pending reboot switch).
    mode: Mode,
    /// Mode actually driving the internal display for this boot.
    active_mode: Mode,
    access: Access,
    modes: []const Mode,
    reboot_required: bool,
    /// False when booted directly on the NVIDIA MUX (`gpu_mux_mode == 0`).
    can_disable_dgpu: bool,
    failure: ?[]const u8 = null,
};

pub const WritePlan = struct {
    mux: ?u8 = null,
    dgpu_disable: ?u8 = null,
};

pub fn vendorToMux(vendor: []const u8) ?u8 {
    if (std.mem.eql(u8, vendor, "0x10de")) return 0; // NVIDIA
    if (std.mem.eql(u8, vendor, "0x1002") or std.mem.eql(u8, vendor, "0x8086")) return 1; // AMD / Intel
    return null;
}

pub fn deriveMode(mux: ?u8, dgpu_disabled: ?u8) Mode {
    if (mux == 0) return .nvidia;
    if (dgpu_disabled == 1) return .integrated;
    return .hybrid;
}

pub fn supportedModes(has_mux: bool, has_dgpu_disable: bool) []const Mode {
    if (has_mux and has_dgpu_disable) return &.{ .integrated, .hybrid, .nvidia };
    if (has_dgpu_disable) return &.{ .integrated, .hybrid };
    if (has_mux) return &.{ .hybrid, .nvidia };
    return &.{};
}

pub fn planWrite(target: Mode, active_mux: ?u8, has_mux: bool, has_dgpu_disable: bool) error{ UnsupportedMode, RebootToHybridFirst }!WritePlan {
    switch (target) {
        .integrated => {
            if (!has_dgpu_disable) return error.UnsupportedMode;
            if (active_mux == 0) return error.RebootToHybridFirst;
            return .{
                .mux = if (has_mux) 1 else null,
                .dgpu_disable = 1,
            };
        },
        .hybrid => {
            if (!has_mux and !has_dgpu_disable) return error.UnsupportedMode;
            return .{
                .mux = if (has_mux) 1 else null,
                .dgpu_disable = if (has_dgpu_disable) 0 else null,
            };
        },
        .nvidia => {
            if (!has_mux) return error.UnsupportedMode;
            return .{
                .mux = 0,
                .dgpu_disable = if (has_dgpu_disable) 0 else null,
            };
        },
    }
}

fn readBit(arena: Allocator, io: std.Io, file: []const u8) ?u8 {
    const val = sysfs.number(arena, io, sysfs_dir, file) orelse return null;
    return if (val == 0) 0 else 1;
}

fn fileWritable(arena: Allocator, file: []const u8) bool {
    const path = std.fmt.allocPrintSentinel(arena, "{s}/{s}", .{ sysfs_dir, file }, 0) catch return false;
    return std.c.access(path, std.c.W_OK) == 0;
}

fn writeBit(arena: Allocator, file: []const u8, value: u8) !void {
    const path = try std.fmt.allocPrintSentinel(arena, "{s}/{s}", .{ sysfs_dir, file }, 0);
    const fd = std.c.open(path, .{ .ACCMODE = .WRONLY, .CLOEXEC = true }, @as(std.c.mode_t, 0));
    if (fd < 0) {
        return switch (std.c.errno(fd)) {
            .ACCES, .PERM => error.PermissionDenied,
            else => error.WriteFailed,
        };
    }
    defer _ = std.c.close(fd);
    const byte: [1]u8 = .{if (value == 0) '0' else '1'};
    const n = std.c.write(fd, &byte, byte.len);
    if (n != byte.len) {
        return switch (std.c.errno(n)) {
            .ACCES, .PERM => error.PermissionDenied,
            .BUSY => error.DeviceBusy,
            else => error.WriteFailed,
        };
    }
}

/// Inspects connected internal display (`cardN-eDP-*`) to find which GPU owns this boot's MUX.
fn detectActiveMux(arena: Allocator, io: std.Io) ?u8 {
    var dir = std.Io.Dir.openDirAbsolute(io, drm_dir, .{ .iterate = true }) catch return null;
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        if (!std.mem.startsWith(u8, entry.name, "card")) continue;
        if (std.mem.indexOf(u8, entry.name, "-eDP-") == null) continue;
        const dash = std.mem.indexOfScalar(u8, entry.name, '-') orelse continue;
        const conn_path = std.fs.path.join(arena, &.{ drm_dir, entry.name }) catch continue;
        const status = sysfs.text(arena, io, conn_path, "status") orelse continue;
        if (!std.mem.eql(u8, status, "connected")) continue;
        const card = entry.name[0..dash];
        const vendor_dir = std.fs.path.join(arena, &.{ drm_dir, card, "device" }) catch continue;
        const vendor = sysfs.text(arena, io, vendor_dir, "vendor") orelse continue;
        if (vendorToMux(vendor)) |mux| return mux;
    }
    return null;
}

pub fn read(arena: Allocator, io: std.Io, boot_mux: ?u8, failure: ?[]const u8) ?State {
    const mux = readBit(arena, io, "gpu_mux_mode");
    const dgpu_disabled = readBit(arena, io, "dgpu_disable");
    const has_mux = mux != null;
    const has_dgpu_disable = dgpu_disabled != null;
    if (!has_mux and !has_dgpu_disable) return null;

    var writable = true;
    if (has_mux and !fileWritable(arena, "gpu_mux_mode")) writable = false;
    if (has_dgpu_disable and !fileWritable(arena, "dgpu_disable")) writable = false;

    const active_mux = detectActiveMux(arena, io) orelse boot_mux orelse mux;
    const mode = deriveMode(mux, dgpu_disabled);
    const active_mode = deriveMode(active_mux, dgpu_disabled);
    const reboot_required = has_mux and mux != active_mux;

    return .{
        .mode = mode,
        .active_mode = active_mode,
        .access = if (writable) .ready else .locked,
        .modes = supportedModes(has_mux, has_dgpu_disable),
        .reboot_required = reboot_required,
        .can_disable_dgpu = has_dgpu_disable and active_mux != 0,
        .failure = failure,
    };
}

pub const Reader = struct {
    allocator: Allocator,
    io: std.Io,
    listener: Listener,
    loop: *aerogel.Tasks,
    boot_mux: ?u8 = null,
    boot_checked: bool = false,
    pending_mode: ?Mode = null,
    failure: ?[]const u8 = null,

    pub fn request(self: *Reader) void {
        self.loop.postOnce(self, send, 0) catch {};
    }

    pub fn setMode(self: *Reader, mode: Mode) void {
        self.pending_mode = mode;
        self.loop.postOnce(self, apply, 0) catch {};
    }

    fn ensureBootMux(self: *Reader, arena: Allocator) void {
        if (self.boot_checked) return;
        self.boot_checked = true;
        self.boot_mux = detectActiveMux(arena, self.io) orelse readBit(arena, self.io, "gpu_mux_mode");
    }

    fn send(self: *Reader) void {
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        self.ensureBootMux(a);
        self.listener.send(.{ .gpu = read(a, self.io, self.boot_mux, self.failure) });
    }

    fn apply(self: *Reader) void {
        const target = self.pending_mode orelse return;
        self.pending_mode = null;

        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        self.ensureBootMux(a);

        const mux = readBit(a, self.io, "gpu_mux_mode");
        const dgpu_disabled = readBit(a, self.io, "dgpu_disable");
        const active_mux = detectActiveMux(a, self.io) orelse self.boot_mux orelse mux;
        const plan = planWrite(target, active_mux, mux != null, dgpu_disabled != null) catch |err| {
            self.failure = switch (err) {
                error.RebootToHybridFirst => "Switch to Hybrid and reboot first to disable NVIDIA.",
                error.UnsupportedMode => "This GPU mode is not supported on this laptop.",
            };
            self.listener.send(.{ .gpu = read(a, self.io, self.boot_mux, self.failure) });
            return;
        };

        self.failure = null;
        // Write order matters: enable dGPU before switching MUX to NVIDIA; switch MUX to Hybrid before disabling dGPU.
        const result: ?anyerror = blk: {
            if (target == .integrated) {
                if (plan.mux) |v| if (mux != v) writeBit(a, "gpu_mux_mode", v) catch |e| break :blk e;
                if (plan.dgpu_disable) |v| if (dgpu_disabled != v) writeBit(a, "dgpu_disable", v) catch |e| break :blk e;
            } else {
                if (plan.dgpu_disable) |v| if (dgpu_disabled != v) writeBit(a, "dgpu_disable", v) catch |e| break :blk e;
                if (plan.mux) |v| if (mux != v) writeBit(a, "gpu_mux_mode", v) catch |e| break :blk e;
            }
            break :blk null;
        };

        if (result) |err| {
            self.failure = switch (err) {
                error.PermissionDenied => "Permission denied. Run sudo make gpu-rules in minidesktop/bar.",
                error.DeviceBusy => "NVIDIA GPU is busy. Close apps using it and try again.",
                else => "Could not switch GPU mode.",
            };
        }
        self.listener.send(.{ .gpu = read(a, self.io, self.boot_mux, self.failure) });
    }
};
