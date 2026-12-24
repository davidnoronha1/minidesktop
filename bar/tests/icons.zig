const std = @import("std");
const icons_mod = @import("aerogel").utils.icons;
const Icons = icons_mod.Icons;
const parseIniValue = icons_mod.parseIniValue;
const parseDesktopEntry = icons_mod.parseDesktopEntry;
const encodeDataUrl = icons_mod.encodeDataUrl;

test "parseDesktopEntry matches StartupWMClass case-insensitively" {
    const desktop =
        \\[Desktop Entry]
        \\Name=Zed
        \\StartupWMClass=dev.zed.Zed
        \\Icon=zed
        \\
        \\[Desktop Action New]
        \\Icon=other
        \\
    ;
    try std.testing.expectEqualStrings("zed", parseDesktopEntry(desktop, "dev.zed.zed").?);
    try std.testing.expect(parseDesktopEntry(desktop, "foot") == null);
    try std.testing.expectEqualStrings("zed", parseIniValue(desktop, "Desktop Entry", "Icon").?);
}

test "encodeDataUrl encodes SVG" {
    const url = try encodeDataUrl(std.testing.allocator, "image/svg+xml", "<svg/>");
    defer std.testing.allocator.free(url);
    try std.testing.expectEqualStrings("data:image/svg+xml;base64,PHN2Zy8+", url);
}

test "find looks in the application's own folder and rejects traversal" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "custom.svg", .data = "<svg/>" });
    try tmp.dir.createDirPath(io, "hicolor/32x32/status");
    try tmp.dir.writeFile(io, .{ .sub_path = "hicolor/32x32/status/themed.png", .data = "x" });
    const dir = try tmp.dir.realPathFileAlloc(io, ".", alloc);
    defer alloc.free(dir);
    const icons: Icons = .{ .io = io, .app_dirs = &.{}, .icon_dirs = &.{}, .themes = &.{"hicolor"} };

    const file = try std.fs.path.join(alloc, &.{ dir, "custom.svg" });
    defer alloc.free(file);
    for ([_][2][]const u8{
        .{ "custom", "data:image/svg+xml;base64,PHN2Zy8+" },
        .{ "custom.svg", "data:image/svg+xml;base64,PHN2Zy8+" },
        .{ file, "data:image/svg+xml;base64,PHN2Zy8+" },
        .{ "themed", "data:image/png;base64,eA==" },
    }) |expected| {
        const url = icons.find(alloc, expected[0], dir).?;
        defer alloc.free(url);
        try std.testing.expectEqualStrings(expected[1], url);
    }
    try std.testing.expectEqual(null, icons.find(alloc, "../etc/passwd", dir));
    try std.testing.expectEqual(null, icons.find(alloc, "custom", ""));
}
