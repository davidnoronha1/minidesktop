const std = @import("std");
const Allocator = std.mem.Allocator;
const state_mod = @import("state.zig");
const spawn_mod = @import("spawn.zig");

/// Parse `wpctl get-volume @DEFAULT_AUDIO_SINK@` output, e.g.:
///   "Volume: 0.45"
///   "Volume: 0.45 [MUTED]"
pub fn parseWpctlVolume(output: []const u8) ?struct { volume: u32, muted: bool } {
    const trimmed = std.mem.trim(u8, output, " \t\r\n");
    const prefix = "Volume:";
    const idx = std.mem.indexOf(u8, trimmed, prefix) orelse return null;
    const rest = std.mem.trim(u8, trimmed[idx + prefix.len ..], " \t");
    const end = std.mem.indexOfAny(u8, rest, " \t\r\n") orelse rest.len;
    const num_str = rest[0..end];
    const val = std.fmt.parseFloat(f64, num_str) catch return null;
    const pct_f = @round(@max(0.0, val) * 100.0);
    const pct: u32 = @intFromFloat(@min(pct_f, 1000.0));
    const muted = std.mem.indexOf(u8, trimmed, "[MUTED]") != null;
    return .{ .volume = pct, .muted = muted };
}

/// Detect whether the default sink in `pactl list sinks` output is a headphone/headset.
pub fn detectHeadphoneFromPactl(sinks_output: []const u8, default_sink: []const u8) bool {
    const needle = std.mem.trim(u8, default_sink, " \t\r\n");
    if (needle.len == 0) return false;

    var in_target = false;
    var found_active_port = false;
    var saw_headphone_hint = false;

    var lines = std.mem.splitScalar(u8, sinks_output, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (std.mem.startsWith(u8, line, "Sink #")) {
            if (in_target) break;
            continue;
        }
        if (std.mem.startsWith(u8, line, "Name: ")) {
            const name = std.mem.trim(u8, line["Name: ".len..], " \t");
            in_target = std.mem.eql(u8, name, needle);
            found_active_port = false;
            saw_headphone_hint = false;
            continue;
        }
        if (!in_target) continue;

        if (std.mem.startsWith(u8, line, "Active Port: ")) {
            const port = line["Active Port: ".len..];
            found_active_port = true;
            if (containsIgnoreCase(port, "headphone") or containsIgnoreCase(port, "headset")) {
                return true;
            }
            return false;
        }
        if (std.mem.startsWith(u8, line, "device.form_factor = ") or
            std.mem.startsWith(u8, line, "device.icon_name = ") or
            std.mem.startsWith(u8, line, "api.bluez5.icon = "))
        {
            if (containsIgnoreCase(line, "headphone") or containsIgnoreCase(line, "headset")) {
                saw_headphone_hint = true;
            }
        }
    }
    if (in_target and !found_active_port) return saw_headphone_hint;
    return false;
}

/// True if a `pactl subscribe` event line might change default sink volume/mute/port.
pub fn isRelevantPactlEvent(line: []const u8) bool {
    return std.mem.indexOf(u8, line, "on sink #") != null or
        std.mem.indexOf(u8, line, "on server #") != null or
        std.mem.indexOf(u8, line, "on card #") != null;
}

fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (needle.len > haystack.len) return false;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[i .. i + needle.len], needle)) return true;
    }
    return false;
}

pub fn readCurrent(allocator: Allocator, io: std.Io) ?state_mod.Audio {
    const vol_out = spawn_mod.runCapture(
        allocator,
        io,
        &.{ "wpctl", "get-volume", "@DEFAULT_AUDIO_SINK@" },
        4096,
    ) catch return null;
    defer allocator.free(vol_out);

    const parsed = parseWpctlVolume(vol_out) orelse return null;

    var headphone = false;
    if (spawn_mod.runCapture(allocator, io, &.{ "pactl", "get-default-sink" }, 1024)) |def_sink| {
        defer allocator.free(def_sink);
        if (spawn_mod.runCapture(allocator, io, &.{ "pactl", "list", "sinks" }, 256 * 1024)) |sinks| {
            defer allocator.free(sinks);
            headphone = detectHeadphoneFromPactl(sinks, def_sink);
        } else |_| {}
    } else |_| {}

    return .{
        .volume = parsed.volume,
        .muted = parsed.muted,
        .headphone = headphone,
    };
}

pub fn toggleMute(allocator: Allocator) void {
    spawn_mod.spawnDetached(allocator, &.{ "wpctl", "set-mute", "@DEFAULT_AUDIO_SINK@", "toggle" }) catch {};
}

pub fn stepVolume(allocator: Allocator, delta: i32) void {
    if (delta == 0) return;
    const step = if (delta > 0) "5%+" else "5%-";
    spawn_mod.spawnDetached(allocator, &.{ "wpctl", "set-volume", "-l", "1.0", "@DEFAULT_AUDIO_SINK@", step }) catch {};
}

pub const Watcher = struct {
    allocator: Allocator,
    io: std.Io,
    store: *state_mod.Store,
    stopping: std.atomic.Value(bool) = .init(false),
    child_pid: std.atomic.Value(std.c.pid_t) = .init(-1),
    thread: ?std.Thread = null,

    pub fn start(allocator: Allocator, io: std.Io, store: *state_mod.Store) !*Watcher {
        const self = try allocator.create(Watcher);
        errdefer allocator.destroy(self);
        self.* = .{
            .allocator = allocator,
            .io = io,
            .store = store,
        };
        self.thread = try std.Thread.spawn(.{}, runLoop, .{self});
        return self;
    }

    pub fn stop(self: *Watcher) void {
        self.stopping.store(true, .release);
        const pid = self.child_pid.load(.acquire);
        if (pid > 0) {
            _ = std.c.kill(pid, .TERM);
        }
        if (self.thread) |t| {
            t.join();
            self.thread = null;
        }
        self.allocator.destroy(self);
    }

    fn refresh(self: *Watcher) void {
        const audio = readCurrent(self.allocator, self.io);
        self.store.setAudio(audio) catch {};
    }

    fn runLoop(self: *Watcher) void {
        self.refresh();

        var child = std.process.spawn(self.io, .{
            .argv = &.{ "pactl", "subscribe" },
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
        var pending: std.ArrayList(u8) = .empty;
        defer pending.deinit(self.allocator);

        var buf: [4096]u8 = undefined;
        while (!self.stopping.load(.acquire)) {
            const n = std.c.read(stdout.handle, &buf, buf.len);
            if (n < 0) {
                if (std.c.errno(n) == .INTR) continue;
                break;
            }
            if (n == 0) break;

            pending.appendSlice(self.allocator, buf[0..@intCast(n)]) catch break;
            var offset: usize = 0;
            var need_refresh = false;
            while (std.mem.indexOfScalarPos(u8, pending.items, offset, '\n')) |nl| {
                const line = pending.items[offset..nl];
                offset = nl + 1;
                if (isRelevantPactlEvent(line)) need_refresh = true;
            }
            if (offset > 0) {
                const rem = pending.items.len - offset;
                std.mem.copyForwards(u8, pending.items[0..rem], pending.items[offset..]);
                pending.shrinkRetainingCapacity(rem);
            }
            if (need_refresh) self.refresh();
        }
    }
};

test "parseWpctlVolume handles normal and muted output" {
    const a = parseWpctlVolume("Volume: 0.45\n").?;
    try std.testing.expectEqual(@as(u32, 45), a.volume);
    try std.testing.expect(!a.muted);

    const b = parseWpctlVolume("Volume: 0.72 [MUTED]\n").?;
    try std.testing.expectEqual(@as(u32, 72), b.volume);
    try std.testing.expect(b.muted);

    const c = parseWpctlVolume("Volume: 1.00\n").?;
    try std.testing.expectEqual(@as(u32, 100), c.volume);
    try std.testing.expect(parseWpctlVolume("invalid") == null);
}

test "detectHeadphoneFromPactl matches default sink port" {
    const sample =
        "Sink #42\n" ++
        "\tState: SUSPENDED\n" ++
        "\tName: alsa_output.usb\n" ++
        "\tActive Port: analog-output\n" ++
        "Sink #57\n" ++
        "\tState: RUNNING\n" ++
        "\tName: bluez_output.AA\n" ++
        "\t\tdevice.form_factor = \"headset\"\n" ++
        "\tActive Port: headset-output\n";
    try std.testing.expect(!detectHeadphoneFromPactl(sample, "alsa_output.usb"));
    try std.testing.expect(detectHeadphoneFromPactl(sample, "bluez_output.AA\n"));
    try std.testing.expect(!detectHeadphoneFromPactl(sample, "missing"));
}

test "isRelevantPactlEvent filters events" {
    try std.testing.expect(isRelevantPactlEvent("Event 'change' on sink #57"));
    try std.testing.expect(isRelevantPactlEvent("Event 'change' on server #4294967295"));
    try std.testing.expect(!isRelevantPactlEvent("Event 'new' on client #12"));
}
