//! Talks to niri over `$NIRI_SOCKET`: a line of JSON each way.

const std = @import("std");

pub fn connect(io: std.Io, path: []const u8) !std.Io.net.Stream {
    const address: std.Io.net.UnixAddress = try .init(path);
    return address.connect(io);
}

pub fn writeLine(io: std.Io, stream: std.Io.net.Stream, line: []const u8) !void {
    var buf: [256]u8 = undefined;
    var writer = stream.writer(io, &buf);
    try writer.interface.writeAll(line);
    try writer.interface.writeByte('\n');
    try writer.interface.flush();
}

/// The value of an action that takes no arguments; `.{}` would be written as an array.
pub const NoArgs = struct {};

/// Ask `$NIRI_SOCKET` to do `action`, such as `.{ .CloseWindow = .{ .id = 1 } }`.
pub fn sendAction(io: std.Io, socket_path: []const u8, action: anytype) !void {
    var buf: [256]u8 = undefined;
    var request: std.Io.Writer = .fixed(&buf);
    try std.json.Stringify.value(.{ .Action = action }, .{}, &request);

    const stream = try connect(io, socket_path);
    defer stream.close(io);
    try writeLine(io, stream, request.buffered());

    // Read the one line of reply, so niri doesn't log a broken pipe. It comes at once; this is on
    // the loop that serves the page, so don't hang with a niri that hangs.
    var ready = [_]std.posix.pollfd{.{ .fd = stream.socket.handle, .events = std.posix.POLL.IN, .revents = 0 }};
    if (try std.posix.poll(&ready, 1000) == 0) return error.NoReply;
    var reply_buf: [512]u8 = undefined;
    var reader = stream.reader(io, &reply_buf);
    _ = reader.interface.discardDelimiterInclusive('\n') catch {};
}

/// Send a one-line JSON request (such as `"\"Windows\""`) to `$NIRI_SOCKET` and return the reply line.
pub fn sendRequest(arena: std.mem.Allocator, io: std.Io, socket_path: []const u8, req: []const u8, max_bytes: usize) ![]const u8 {
    const stream = try connect(io, socket_path);
    defer stream.close(io);
    try writeLine(io, stream, req);

    var out: std.ArrayList(u8) = .empty;
    var buf: [4096]u8 = undefined;
    var ready = [_]std.posix.pollfd{.{ .fd = stream.socket.handle, .events = std.posix.POLL.IN, .revents = 0 }};
    while (true) {
        if (try std.posix.poll(&ready, 1000) == 0) return error.NoReply;
        const n = std.c.read(stream.socket.handle, &buf, buf.len);
        if (n < 0 and std.c.errno(n) == .INTR) continue;
        if (n <= 0) break;
        const chunk = buf[0..@intCast(n)];
        if (std.mem.indexOfScalar(u8, chunk, '\n')) |nl| {
            if (out.items.len + nl > max_bytes) return error.StreamTooLong;
            try out.appendSlice(arena, chunk[0..nl]);
            return out.items;
        }
        if (out.items.len + chunk.len > max_bytes) return error.StreamTooLong;
        try out.appendSlice(arena, chunk);
    }
    return out.items;
}
