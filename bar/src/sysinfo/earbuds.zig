//! Left, right and case batteries of Nothing and CMF earbuds. BlueZ only has one figure for the
//! pair; these come from the maker's protocol on an RFCOMM channel, as worked out by
//! github.com/radiance-project/ear-web.

const std = @import("std");
const c = std.c;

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

/// CRC-16/MODBUS.
fn crc16(data: []const u8) u16 {
    var crc: u16 = 0xFFFF;
    for (data) |byte| {
        crc ^= byte;
        for (0..8) |_| crc = if (crc & 1 != 0) (crc >> 1) ^ 0xA001 else crc >> 1;
    }
    return crc;
}

fn request(operation: u8) [10]u8 {
    var frame = [10]u8{ 0x55, 0x60, 0x01, battery_request & 0xff, battery_request >> 8, 0, 0, operation, 0, 0 };
    std.mem.writeInt(u16, frame[8..10], crc16(frame[0..8]), .little);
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
extern "c" fn connect(fd: c_int, addr: *const SockaddrRc, len: c.socklen_t) c_int;

/// Ask once. Blocks for a few seconds at most.
pub fn query(mac: *const [17]u8) ?Parts {
    var address: SockaddrRc = .{ .family = AF_BLUETOOTH, .address = undefined, .channel = channel };
    // The kernel wants the address low byte first.
    for (0..6) |i| address.address[5 - i] = std.fmt.parseInt(u8, mac[i * 3 ..][0..2], 16) catch return null;

    const fd = c.socket(AF_BLUETOOTH, c.SOCK.STREAM | c.SOCK.CLOEXEC, BTPROTO_RFCOMM);
    if (fd < 0) return null;
    defer _ = c.close(fd);
    // Bluetooth sockets take the send timeout for connect too.
    const timeout: c.timeval = .{ .sec = 4, .usec = 0 };
    _ = c.setsockopt(fd, c.SOL.SOCKET, c.SO.SNDTIMEO, &timeout, @sizeOf(c.timeval));
    if (connect(fd, &address, @sizeOf(SockaddrRc)) != 0) return null;

    const frame = request(1);
    if (c.write(fd, &frame, frame.len) != frame.len) return null;

    var buf: [512]u8 = undefined;
    var len: usize = 0;
    var fds = [1]std.posix.pollfd{.{ .fd = fd, .events = std.posix.POLL.IN, .revents = 0 }};
    while (len < buf.len) {
        if (c.poll(&fds, fds.len, 1500) <= 0) return null;
        const n = c.read(fd, buf[len..].ptr, buf.len - len);
        if (n <= 0) return null;
        len += @intCast(n);
        if (parseReply(buf[0..len])) |parts| return parts;
    }
    return null;
}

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
