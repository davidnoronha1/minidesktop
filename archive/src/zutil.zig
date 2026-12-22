const std = @import("std");

pub fn dupeZ(allocator: std.mem.Allocator, s: []const u8) ![:0]u8 {
    return allocator.dupeSentinel(u8, s, 0);
}
