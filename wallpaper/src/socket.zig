//! Unix sockets in $XDG_RUNTIME_DIR, which only this user can open: where a live wallpaper takes edits
//! (Edit.zig), and where the preview draws (Preview.zig). Also used by ../window/native.zig.

const std = @import("std");
const linux = std.os.linux;

fn address(path: []const u8) !linux.sockaddr.un {
    var to: linux.sockaddr.un = .{ .path = @splat(0) };
    if (path.len >= to.path.len) return error.NameTooLong;
    @memcpy(to.path[0..path.len], path);
    return to;
}

fn open() !linux.fd_t {
    const socket = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
    return if (linux.errno(socket) == .SUCCESS) @intCast(socket) else error.NoSocket;
}

/// Takes the place of an older one's.
pub fn listen(path: []const u8) !linux.fd_t {
    const at = try address(path);
    const socket = try open();
    errdefer _ = linux.close(socket);
    _ = linux.unlink(@ptrCast(&at.path));
    if (linux.errno(linux.bind(socket, @ptrCast(&at), @sizeOf(@TypeOf(at)))) != .SUCCESS) return error.NoSocket;
    if (linux.errno(linux.listen(socket, 4)) != .SUCCESS) return error.NoSocket;
    return socket;
}

/// error.NobodyListens if none is there.
pub fn connect(path: []const u8) !linux.fd_t {
    const at = try address(path);
    const socket = try open();
    errdefer _ = linux.close(socket);
    if (linux.errno(linux.connect(socket, &at, @sizeOf(@TypeOf(at)))) != .SUCCESS) return error.NobodyListens;
    return socket;
}

/// The next connection, which gives up on reading or writing after `timeout_ms`, so that one that
/// doesn't go on can't stop the program.
pub fn accept(socket: linux.fd_t, timeout_ms: u32) !linux.fd_t {
    const accepted = linux.accept4(socket, null, null, linux.SOCK.CLOEXEC);
    if (linux.errno(accepted) != .SUCCESS) return error.NoConnection;
    const from: linux.fd_t = @intCast(accepted);
    const wait: linux.timeval = .{ .sec = timeout_ms / 1000, .usec = timeout_ms % 1000 * 1000 };
    for ([_]u32{ linux.SO.RCVTIMEO, linux.SO.SNDTIMEO }) |option| {
        _ = linux.setsockopt(from, linux.SOL.SOCKET, option, @ptrCast(&wait), @sizeOf(linux.timeval));
    }
    return from;
}

/// Until the other end stops writing.
pub fn readAll(arena: std.mem.Allocator, from: linux.fd_t, max_size: usize) ![]u8 {
    var all: std.ArrayList(u8) = .empty;
    while (all.items.len < max_size) {
        const space = try all.addManyAsSlice(arena, @max(16 << 10, all.items.len / 2));
        const len = linux.read(from, space.ptr, space.len);
        const ok = linux.errno(len) == .SUCCESS;
        all.shrinkRetainingCapacity(all.items.len - space.len + if (ok) len else 0);
        if (!ok and linux.errno(len) != .INTR) return error.NotRead;
        if (ok and len == 0) return all.items;
    }
    return error.TooLarge;
}

/// Without SIGPIPE when the other end is gone: MSG_NOSIGNAL, as aerogel, which loads the window's library,
/// doesn't ignore it.
pub fn writeAll(to: linux.fd_t, bytes: []const u8) !void {
    var rest = bytes;
    while (rest.len > 0) {
        const len = linux.sendto(to, rest.ptr, rest.len, linux.MSG.NOSIGNAL, null, 0);
        switch (linux.errno(len)) {
            .SUCCESS => rest = rest[len..],
            .INTR => {},
            else => return error.NotWritten,
        }
    }
}
