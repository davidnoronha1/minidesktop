//! Left, right and case batteries of Nothing and CMF earbuds. BlueZ only has one figure for the
//! pair; these come from the maker's protocol on an RFCOMM channel, as worked out by
//! github.com/radiance-project/ear-web. `Asker` decides when to ask; `bluetooth.zig` runs it.

const std = @import("std");
const c = std.c;
const bluetooth = @import("../bluetooth.zig");

/// The service that marks a device as speaking this protocol.
pub const service_uuid = "aeac4a03-dff5-498f-843a-34487cf133eb";

/// Where CMF Buds serve it. The proper way to find it is an SDP query.
const channel = 15;

const battery_request = 0xC007;
const battery_response = 0x4007;

pub const Part = struct { battery: u8, charging: bool };

/// A part is null when the earbuds don't report it: not connected to them right now.
pub const Parts = struct {
    left: ?Part = null,
    right: ?Part = null,
    case: ?Part = null,
};

fn request(operation: u8) [10]u8 {
    var frame = [10]u8{ 0x55, 0x60, 0x01, battery_request & 0xff, battery_request >> 8, 0, 0, operation, 0, 0 };
    std.mem.writeInt(u16, frame[8..10], std.hash.crc.@"CRC-16/MODBUS".hash(frame[0..8]), .little);
    return frame;
}

/// The payload is a count, then (id, level | charging bit) pairs. CMF Buds send a count that
/// can exceed the pairs that follow, so the length decides.
fn parsePayload(payload: []const u8) Parts {
    var parts: Parts = .{};
    var i: usize = 1;
    while (i + 1 < payload.len) : (i += 2) {
        const part: Part = .{ .battery = @min(payload[i + 1] & 0x7f, 100), .charging = payload[i + 1] & 0x80 != 0 };
        switch (payload[i]) {
            2 => parts.left = part,
            3 => parts.right = part,
            4 => parts.case = part,
            else => {},
        }
    }
    return parts;
}

/// The battery reply among the frames received so far. Frames are an 8 byte header, the
/// payload, and a checksum if bit 0x20 of the second byte says so.
pub fn parseReply(data: []const u8) ?Parts {
    var rest = data;
    while (rest.len >= 8 and rest[0] == 0x55) {
        const len = std.mem.readInt(u16, rest[5..7], .little);
        const end = 8 + @as(usize, len);
        if (end > rest.len) return null;
        if (std.mem.readInt(u16, rest[3..5], .little) == battery_response) return parsePayload(rest[8..end]);
        rest = rest[@min(rest.len, end + @as(usize, if (rest[1] & 0x20 != 0) 2 else 0))..];
    }
    return null;
}

const AF_BLUETOOTH = 31;
const BTPROTO_RFCOMM = 3;
const SockaddrRc = extern struct { family: u16, address: [6]u8, channel: u8 };

/// One question to one pair, asked without ever waiting: poll `pollfd()`, then call `step`.
pub const Query = struct {
    fd: c_int,
    /// Give up if nothing has happened by then.
    deadline: i64,
    sent: bool = false,
    buf: [512]u8 = undefined,
    len: usize = 0,

    pub const Result = union(enum) { pending, failed, done: Parts };

    /// Start connecting. Null if that can't even be tried.
    pub fn start(mac: *const [17]u8, now: i64) ?Query {
        var address: SockaddrRc = .{ .family = AF_BLUETOOTH, .address = undefined, .channel = channel };
        // The kernel wants the address low byte first.
        for (0..6) |i| address.address[5 - i] = std.fmt.parseInt(u8, mac[i * 3 ..][0..2], 16) catch return null;

        const fd = c.socket(AF_BLUETOOTH, c.SOCK.STREAM | c.SOCK.CLOEXEC | c.SOCK.NONBLOCK, BTPROTO_RFCOMM);
        if (fd < 0) return null;
        const rc = c.connect(fd, @ptrCast(&address), @sizeOf(SockaddrRc));
        if (rc != 0 and c.errno(rc) != .INPROGRESS) {
            _ = c.close(fd);
            return null;
        }
        return .{ .fd = fd, .deadline = now + 4000 };
    }

    pub fn close(self: Query) void {
        _ = c.close(self.fd);
    }

    pub fn pollfd(self: Query) std.posix.pollfd {
        return .{ .fd = self.fd, .events = if (self.sent) std.posix.POLL.IN else std.posix.POLL.OUT, .revents = 0 };
    }

    pub fn step(self: *Query, revents: i16, now: i64) Result {
        if (revents == 0) return if (now >= self.deadline) .failed else .pending;
        if (!self.sent) {
            var err: c_int = 0;
            var size: c.socklen_t = @sizeOf(c_int);
            if (c.getsockopt(self.fd, c.SOL.SOCKET, c.SO.ERROR, &err, &size) != 0 or err != 0) return .failed;
            const frame = request(1);
            if (c.write(self.fd, &frame, frame.len) != frame.len) return .failed;
            self.sent = true;
        } else {
            const n = c.read(self.fd, self.buf[self.len..].ptr, self.buf.len - self.len);
            if (n <= 0) return .failed;
            self.len += @intCast(n);
            if (parseReply(self.buf[0..self.len])) |parts| return .{ .done = parts };
            if (self.len == self.buf.len) return .failed;
        }
        self.deadline = now + 1500;
        return .pending;
    }
};

/// Earbuds don't announce changes to their parts. They are asked when they connect, when BlueZ
/// reports a new figure for the pair and when someone looks, and otherwise only this often.
const every_ms = 5 * 60_000;
/// Another program or phone may be holding their channel: try again this soon, this often.
const retry_ms = 30_000;
const retries = 3;
/// Earbuds that have just connected may not accept the channel at once.
const ready_ms = 2_000;
const max_pairs = 4;
const Pair = struct { mac: [17]u8, battery: ?u8, parts: ?Parts = null };

/// The pairs being asked, one after another.
const Round = struct {
    pairs: [max_pairs]Pair,
    len: usize,
    i: usize = 0,
    query: ?Query = null,
    changed: bool = false,
    failed: bool = false,
};

pub const Asker = struct {
    /// Connected earbuds and their last answer.
    pairs: [max_pairs]Pair = undefined,
    len: usize = 0,
    round: ?Round = null,
    /// When to ask again.
    ask_at: ?i64 = null,
    /// Ask as soon as the current round is over.
    wanted: bool = false,
    connected: bool = false,
    failures: u32 = 0,

    pub fn deinit(self: *Asker) void {
        if (self.round) |round| {
            if (round.query) |query| query.close();
        }
    }

    /// Someone has started looking.
    pub fn look(self: *Asker) void {
        self.wanted = true;
    }

    /// Note which earbuds are connected, and give them their last answers.
    pub fn attach(self: *Asker, devices: []bluetooth.Device) void {
        var next: [max_pairs]Pair = undefined;
        var len: usize = 0;
        var added = false;
        var changed = false;
        for (devices) |*device| {
            if (!device.connected or !device.has_parts or !bluetooth.isAddress(device.mac) or len == next.len) continue;
            next[len] = .{ .mac = device.mac[0..17].*, .battery = device.battery };
            for (self.pairs[0..self.len]) |old| {
                if (std.mem.eql(u8, &old.mac, &next[len].mac)) {
                    next[len].parts = old.parts;
                    if (old.battery != device.battery) changed = true;
                    break;
                }
            } else added = true;
            device.parts = next[len].parts;
            len += 1;
        }
        @memcpy(self.pairs[0..len], next[0..len]);
        self.len = len;
        if (added) self.connected = true;
        if (added or changed) self.wanted = true;
    }

    pub fn pollfd(self: *const Asker) std.posix.pollfd {
        if (self.round) |round| {
            if (round.query) |query| return query.pollfd();
        }
        return .{ .fd = -1, .events = 0, .revents = 0 };
    }

    pub fn deadline(self: *const Asker) ?i64 {
        if (self.round) |round| return if (round.query) |query| query.deadline else null;
        // At once, when asked to.
        return if (self.wanted) 0 else self.ask_at;
    }

    /// True if an answer has changed, so the devices should be read again.
    pub fn step(self: *Asker, revents: i16, now: i64) bool {
        if (self.round == null) {
            if (self.wanted) {
                self.wanted = false;
                if (self.connected) self.failures = 0;
                self.ask_at = now + @as(i64, if (self.connected) ready_ms else 0);
                self.connected = false;
            }
            const at = self.ask_at orelse return false;
            if (now < at) return false;
            self.ask_at = null;
            self.round = .{ .pairs = self.pairs, .len = self.len };
            return self.askNext(now);
        }
        const round = &self.round.?;
        const query = &(round.query orelse return false);
        switch (query.step(revents, now)) {
            .pending => return false,
            // The last answer stays if there is no new one.
            .failed => round.failed = true,
            .done => |parts| for (self.pairs[0..self.len]) |*current| {
                if (!std.mem.eql(u8, &current.mac, &round.pairs[round.i].mac)) continue;
                if (current.parts == null or !std.meta.eql(current.parts.?, parts)) round.changed = true;
                current.parts = parts;
            },
        }
        query.close();
        round.query = null;
        round.i += 1;
        return self.askNext(now);
    }

    /// Start on the next pair, or end the round.
    fn askNext(self: *Asker, now: i64) bool {
        const round = &self.round.?;
        while (round.i < round.len) : (round.i += 1) {
            round.query = Query.start(&round.pairs[round.i].mac, now);
            if (round.query != null) return false;
            round.failed = true;
        }
        const len = round.len;
        const failed = round.failed;
        const changed = round.changed;
        self.round = null;
        self.failures = if (failed) self.failures + 1 else 0;
        if (len > 0) {
            self.ask_at = now + @as(i64, if (failed and self.failures <= retries) retry_ms else every_ms);
        }
        return changed;
    }
};

test "parseReply reads a CMF Buds answer with one bud present" {
    const reply = [_]u8{ 0x55, 0x60, 0x01, 0x07, 0x40, 0x03, 0x00, 0x01, 0x02, 0x03, 0x32, 0x51, 0x25 };
    const parts = parseReply(&reply).?;
    try std.testing.expectEqual(@as(u8, 50), parts.right.?.battery);
    try std.testing.expect(parts.left == null and parts.case == null);
    try std.testing.expect(parseReply(reply[0..9]) == null);
}

test "parseReply skips other frames and reads the charging bit" {
    const data = [_]u8{ 0x55, 0x00, 0x01, 0x01, 0xE0, 0x01, 0x00, 0x00, 0xff } ++
        [_]u8{ 0x55, 0x00, 0x01, 0x07, 0x40, 0x07, 0x00, 0x01, 0x03, 0x02, 0x5a, 0x03, 0x50, 0x04, 0xe4 };
    const parts = parseReply(&data).?;
    try std.testing.expectEqual(@as(u8, 90), parts.left.?.battery);
    try std.testing.expectEqual(@as(u8, 80), parts.right.?.battery);
    try std.testing.expect(parts.case.?.charging);
    try std.testing.expectEqual(@as(u8, 100), parts.case.?.battery);
}

test "parseReply reads a CMF Buds answer with both buds" {
    const reply = [_]u8{ 0x55, 0x60, 0x01, 0x07, 0x40, 0x05, 0x00, 0x01, 0x02, 0x02, 0x64, 0x03, 0x32, 0x9c, 0x82 };
    const parts = parseReply(&reply).?;
    try std.testing.expectEqual(@as(u8, 100), parts.left.?.battery);
    try std.testing.expectEqual(@as(u8, 50), parts.right.?.battery);
    try std.testing.expect(parts.case == null);
}

test "request is a framed battery query" {
    const frame = request(1);
    try std.testing.expectEqualSlices(u8, &.{ 0x55, 0x60, 0x01, 0x07, 0xc0, 0x00, 0x00, 0x01 }, frame[0..8]);
}
