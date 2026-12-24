const std = @import("std");
const safety = @import("../src/safety.zig");
const sanitizeEntryPath = safety.sanitizeEntryPath;

test "sanitizeEntryPath blocks traversal and normalizes" {
    const a = std.testing.allocator;
    try std.testing.expectError(error.UnsafePath, sanitizeEntryPath(a, "../etc/passwd"));
    try std.testing.expectError(error.UnsafePath, sanitizeEntryPath(a, "a/../../b"));
    try std.testing.expectError(error.UnsafePath, sanitizeEntryPath(a, "a/..\\b"));
    try std.testing.expectError(error.UnsafePath, sanitizeEntryPath(a, "foo\x00bar"));
    try std.testing.expectError(error.EmptyPath, sanitizeEntryPath(a, "/"));
    try std.testing.expectError(error.EmptyPath, sanitizeEntryPath(a, "././"));

    const p1 = try sanitizeEntryPath(a, "/leading/slash//file.txt");
    defer a.free(p1);
    try std.testing.expectEqualStrings("leading/slash/file.txt", p1);

    const p2 = try sanitizeEntryPath(a, "C:\\dir\\sub\\file.txt");
    defer a.free(p2);
    try std.testing.expectEqualStrings("dir/sub/file.txt", p2);

    const p3 = try sanitizeEntryPath(a, "unicodé dir/fílè.txt");
    defer a.free(p3);
    try std.testing.expectEqualStrings("unicodé dir/fílè.txt", p3);
}
