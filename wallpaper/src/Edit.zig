//! An edit of the shader that a live wallpaper draws with. `md-wallpaper --edit JSON` hands it to the
//! one that runs, over a socket. That one has the graphics driver loaded, so it knows within a
//! millisecond or so whether the shader compiles, and only then goes on with it.
//!
//! One edit per connection: the JSON until the end, then an Answer as one byte and what is wrong.

const std = @import("std");
const linux = std.os.linux;
const Options = @import("Options.zig");
const socket = @import("socket.zig");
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

pub const listen = socket.listen;

/// Null if it can't be read, which was answered.
pub fn receive(arena: std.mem.Allocator, edits: linux.fd_t) !?Edit {
    // It sends all of it at once.
    const from = try socket.accept(edits, 200);
    errdefer _ = linux.close(from);
    const text = try socket.readAll(arena, from, max_size);
    const wanted = std.json.parseFromSliceLeaky(Wanted, arena, text, .{ .ignore_unknown_fields = true }) catch {
        (Edit{ .wanted = .{}, .from = from }).reply(.start_over, "");
        _ = linux.close(from);
        return null;
    };
    return .{ .wanted = wanted, .from = from };
}

pub fn reply(edit: Edit, answer: Answer, text: []const u8) void {
    socket.writeAll(edit.from, &.{@backingInt(answer)}) catch return;
    socket.writeAll(edit.from, text) catch return;
}

/// The other end. Returns what to exit with, and prints what is wrong.
pub fn send(path: []const u8, wanted: []const u8) !u8 {
    const none = @backingInt(Answer.start_over);
    // None is live.
    const to = socket.connect(path) catch return none;
    defer _ = linux.close(to);
    socket.writeAll(to, wanted) catch return none;
    _ = linux.shutdown(to, linux.SHUT.WR);
    var memory: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer memory.deinit();
    const answer = socket.readAll(memory.allocator(), to, max_size) catch return none;
    // It ended meanwhile.
    if (answer.len == 0) return none;
    _ = linux.write(2, answer[1..].ptr, answer.len - 1);
    return answer[0];
}
