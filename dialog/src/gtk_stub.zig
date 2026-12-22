const std = @import("std");
const frontend = @import("frontend.zig");

pub fn asFrontend() frontend.Frontend {
    unreachable;
}

pub fn isAvailable(_: *const std.process.Environ.Map) bool {
    return false;
}
