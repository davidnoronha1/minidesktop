const std = @import("std");
const testing = std.testing;

test "freedesktop thumbnail URI encoding and MD5 hash" {
    const uri = try @import("md-shared").thumbnails.formatFileUri(testing.allocator, "/home/david/My Photos/a&b.png");
    defer testing.allocator.free(uri);
    try testing.expectEqualStrings("file:///home/david/My%20Photos/a%26b.png", uri);

    const key = try @import("md-shared").thumbnails.thumbnailKey(testing.allocator, "/home/david/Downloads/pan.jpg");
    try testing.expectEqualStrings("12c49e5bea0f26f972df87dfa914441c", &key);
}
