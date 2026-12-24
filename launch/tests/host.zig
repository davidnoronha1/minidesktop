const std = @import("std");
const host = @import("../src/host.zig");
const testing = std.testing;

test "only web addresses may be opened" {
    for ([_][]const u8{ "https://example.com/?q=a%20b", "http://localhost:8080" }) |url| {
        try testing.expect(host.isWebUrl(url));
    }
    for ([_][]const u8{ "file:///etc/passwd", "javascript:alert(1)", "--help", "", "https:", "https://a b", "mailto:a@b.c" }) |url| {
        try testing.expect(!host.isWebUrl(url));
    }
}

test "call refuses unknown functions, wrong arguments and other schemes" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    // None of these gets as far as the applications or the server.
    var h: host.Host = .{ .apps = undefined, .server = undefined, .token = @splat('0') };
    try testing.expectError(error.UnknownFunction, h.call(arena.allocator(), "apps.remove", "{}"));
    try testing.expectError(error.MissingField, h.call(arena.allocator(), "apps.launch", "{}"));
    try testing.expectError(error.NotAWebAddress, h.call(arena.allocator(), "open.url", "{\"url\":\"file:///etc/passwd\"}"));
}
