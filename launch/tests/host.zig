const std = @import("std");
const host = @import("../src/host.zig");
const testing = std.testing;

test "only web addresses may be opened" {
    for ([_][]const u8{ "https://example.com/?q=a%20b", "http://localhost:8080" }) |url| {
        try testing.expect(@import("md-shared").apps.isWebUrl(url));
    }
    for ([_][]const u8{ "file:///etc/passwd", "javascript:alert(1)", "--help", "", "https:", "https://a b", "mailto:a@b.c" }) |url| {
        try testing.expect(!@import("md-shared").apps.isWebUrl(url));
    }
}

test "capabilities reject non-web schemes and empty chat prompts" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();

    var open_cap: host.OpenCap = .{};
    try testing.expectError(error.NotAWebAddress, open_cap.run(arena.allocator(), .{ .url = .{ .url = "file:///etc/passwd" } }));

    var chat_cap: host.ChatCap = .{};
    try testing.expectError(error.EmptyPrompt, chat_cap.run(arena.allocator(), .{ .open = .{ .prompt = "   " } }));
}

test "freedesktop thumbnail URI encoding and MD5 hash" {
    const uri = try @import("md-shared").thumbnails.formatFileUri(testing.allocator, "/home/david/My Photos/a&b.png");
    defer testing.allocator.free(uri);
    try testing.expectEqualStrings("file:///home/david/My%20Photos/a%26b.png", uri);

    const key = try @import("md-shared").thumbnails.thumbnailKey(testing.allocator, "/home/david/Downloads/pan.jpg");
    try testing.expectEqualStrings("12c49e5bea0f26f972df87dfa914441c", &key);
}
