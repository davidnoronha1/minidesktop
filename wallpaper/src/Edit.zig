//! An edit of the shader that a live wallpaper draws with. `md-wallpaper --edit JSON` hands it to the
//! one that runs, over a socket. That one has the graphics driver loaded, so it knows within a
//! millisecond or so whether the shader compiles, and only then goes on with it.
//!
//! One edit per connection: the JSON until the end, then an Answer as one byte and what is wrong.

const std = @import("std");
const linux = std.os.linux;
const Options = @import("Options.zig");
const Edit = @This();

wanted: Wanted,
/// The connection to answer on.
from: linux.fd_t,

pub const Wanted = struct {
    options: Options = .{},
    /// Without one it's Life's.
    shader: ?[:0]const u8 = null,
};

/// Also what `--edit` exits with.
pub const Answer = enum(u8) { shown = 0, wrong = 1, start_over = 3 };

const max_size = 1 << 20;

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

/// In $XDG_RUNTIME_DIR, which only this user can open. Takes the place of an older one's.
pub fn listen(path: []const u8) !linux.fd_t {
    const at = try address(path);
    const socket = try open();
    errdefer _ = linux.close(socket);
    _ = linux.unlink(@ptrCast(&at.path));
    if (linux.errno(linux.bind(socket, @ptrCast(&at), @sizeOf(@TypeOf(at)))) != .SUCCESS) return error.NoSocket;
    if (linux.errno(linux.listen(socket, 4)) != .SUCCESS) return error.NoSocket;
    return socket;
}

/// Null if it can't be read, which was answered.
pub fn receive(arena: std.mem.Allocator, socket: linux.fd_t) !?Edit {
    const accepted = linux.accept4(socket, null, null, linux.SOCK.CLOEXEC);
    if (linux.errno(accepted) != .SUCCESS) return error.NoConnection;
    const from: linux.fd_t = @intCast(accepted);
    errdefer _ = linux.close(from);
    // It sends all of it at once. Don't let one that doesn't stop the wallpaper.
    const wait: linux.timeval = .{ .sec = 0, .usec = 200_000 };
    for ([_]u32{ linux.SO.RCVTIMEO, linux.SO.SNDTIMEO }) |option| {
        _ = linux.setsockopt(from, linux.SOL.SOCKET, option, @ptrCast(&wait), @sizeOf(linux.timeval));
    }
    const text = try readAll(arena, from);
    const wanted = std.json.parseFromSliceLeaky(Wanted, arena, text, .{ .ignore_unknown_fields = true }) catch {
        (Edit{ .wanted = .{}, .from = from }).reply(.start_over, "");
        _ = linux.close(from);
        return null;
    };
    return .{ .wanted = wanted, .from = from };
}

pub fn reply(edit: Edit, answer: Answer, text: []const u8) void {
    writeAll(edit.from, &.{@backingInt(answer)}) catch return;
    writeAll(edit.from, text) catch return;
}

/// The other end. Returns what to exit with, and prints what is wrong.
pub fn send(path: []const u8, wanted: []const u8) !u8 {
    const at = try address(path);
    const socket = try open();
    defer _ = linux.close(socket);
    const none = @backingInt(Answer.start_over);
    // None is live.
    if (linux.errno(linux.connect(socket, &at, @sizeOf(@TypeOf(at)))) != .SUCCESS) return none;
    writeAll(socket, wanted) catch return none;
    _ = linux.shutdown(socket, linux.SHUT.WR);
    var memory: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer memory.deinit();
    const answer = readAll(memory.allocator(), socket) catch return none;
    // It ended meanwhile.
    if (answer.len == 0) return none;
    writeAll(2, answer[1..]) catch {};
    return answer[0];
}

fn readAll(arena: std.mem.Allocator, from: linux.fd_t) ![]u8 {
    var all: std.ArrayList(u8) = .empty;
    while (all.items.len < max_size) {
        const space = try all.addManyAsSlice(arena, 16 << 10);
        const len = linux.read(from, space.ptr, space.len);
        const ok = linux.errno(len) == .SUCCESS;
        all.shrinkRetainingCapacity(all.items.len - space.len + if (ok) len else 0);
        if (!ok and linux.errno(len) != .INTR) return error.NotRead;
        if (ok and len == 0) return all.items;
    }
    return error.TooLarge;
}

/// Without SIGPIPE when the other end is gone: Zig programs ignore that.
fn writeAll(to: linux.fd_t, bytes: []const u8) !void {
    var rest = bytes;
    while (rest.len > 0) {
        const len = linux.write(to, rest.ptr, rest.len);
        switch (linux.errno(len)) {
            .SUCCESS => rest = rest[len..],
            .INTR => {},
            else => return error.NotWritten,
        }
    }
}
