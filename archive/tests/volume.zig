const std = @import("std");
const volume = @import("../src/volume.zig");
const archiveStem = volume.archiveStem;

test "volume stem and dedup" {
    try std.testing.expectEqualStrings("foo", archiveStem("/tmp/foo.tar.gz"));
    try std.testing.expectEqualStrings("bar", archiveStem("/tmp/bar.7z.001"));
    try std.testing.expectEqualStrings("baz", archiveStem("/tmp/baz.zip"));
    try std.testing.expectEqualStrings("qux", archiveStem("/tmp/qux.tgz"));
    try std.testing.expectEqualStrings("my.file", archiveStem("/tmp/my.file.7z"));
}
