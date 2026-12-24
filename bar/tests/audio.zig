const std = @import("std");
const audio = @import("../src/sysinfo/audio.zig");
const parseDevices = audio.parseDevices;
const isRelevantPactlEvent = audio.isRelevantPactlEvent;

test "parseDevices reads volume, mute, default and headphone, and drops monitors" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const json =
        \\[{"name":"usb","description":"USB","mute":false,"active_port":"analog-output",
        \\  "volume":{"front-left":{"value_percent":"40%"},"front-right":{"value_percent":"153%"}},
        \\  "properties":{"device.icon_name":"audio-headset"}},
        \\ {"name":"bt","description":"Buds","mute":true,"volume":{},
        \\  "properties":{"device.form_factor":"headset"}},
        \\ {"name":"usb.monitor","description":"Monitor of USB"}]
    ;
    const list = try parseDevices(arena.allocator(), json, "bt\n");
    try std.testing.expectEqual(@as(usize, 2), list.len);
    try std.testing.expectEqual(@as(u32, 153), list[0].volume);
    try std.testing.expect(!list[0].headphone and !list[0].default);
    try std.testing.expect(list[1].headphone and list[1].default and list[1].muted);
}

test "isRelevantPactlEvent filters events" {
    try std.testing.expect(isRelevantPactlEvent("Event 'change' on sink #57"));
    try std.testing.expect(isRelevantPactlEvent("Event 'new' on source #3"));
    try std.testing.expect(isRelevantPactlEvent("Event 'new' on sink-input #12"));
    try std.testing.expect(isRelevantPactlEvent("Event 'change' on sink-input #12"));
    try std.testing.expect(isRelevantPactlEvent("Event 'remove' on sink-input #12"));
    try std.testing.expect(!isRelevantPactlEvent("Event 'new' on source-output #3"));
    try std.testing.expect(!isRelevantPactlEvent("Event 'new' on client #12"));
}

test "parsePlayback preserves separate streams and handles missing metadata" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const json =
        \\[{"index":12,"sink":57,"mute":true,
        \\  "volume":{"front-left":{"value_percent":"30%"},"front-right":{"value_percent":"42%"}},
        \\  "properties":{"application.name":"Browser","media.name":"Video","application.icon_name":"browser",
        \\  "application.id":"org.example.Browser","application.process.binary":"browser-bin"}},
        \\ {"index":13,"volume":{"mono":{"value_percent":"0%"}},
        \\  "properties":{"application.name":"Browser","media.name":"Notification"}},
        \\ {"index":16,"volume":{},"volume_writable":false,
        \\  "properties":{"application.name":"","application.process.binary":"player"}},
        \\ {"index":18,"volume":null,"properties":{"media.name":"Music"}},
        \\ {"index":22}]
    ;
    const list = try audio.parsePlayback(arena.allocator(), json);
    try std.testing.expectEqual(@as(usize, 5), list.len);
    try std.testing.expectEqual(@as(u32, 12), list[0].index);
    try std.testing.expectEqualStrings("Browser", list[0].label);
    try std.testing.expectEqualStrings("Video", list[0].media.?);
    try std.testing.expectEqualStrings("browser", list[0].icon_names[0].?);
    try std.testing.expectEqualStrings("org.example.Browser", list[0].icon_names[1].?);
    try std.testing.expectEqualStrings("browser-bin", list[0].icon_names[2].?);
    try std.testing.expectEqual(@as(?u32, 42), list[0].volume);
    try std.testing.expect(list[0].muted);
    try std.testing.expectEqualStrings("Browser", list[1].label);
    try std.testing.expectEqualStrings("Notification", list[1].media.?);
    try std.testing.expectEqual(@as(?u32, 0), list[1].volume);
    try std.testing.expect(list[1].volume_writable);
    try std.testing.expectEqualStrings("player", list[2].label);
    try std.testing.expect(list[2].volume == null and !list[2].volume_writable);
    try std.testing.expectEqualStrings("Music", list[3].label);
    try std.testing.expect(list[3].media == null and list[3].volume == null);
    try std.testing.expectEqualStrings("Playback stream 22", list[4].label);
}

test "resolvePlaybackIcons strips .desktop and rejects traversal paths" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;
    const aerogel = @import("aerogel");
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "hicolor/32x32/apps");
    try tmp.dir.writeFile(io, .{ .sub_path = "hicolor/32x32/apps/player.svg", .data = "<svg/>" });
    const dir = try tmp.dir.realPathFileAlloc(io, ".", alloc);
    defer alloc.free(dir);
    const icons: aerogel.utils.icons.Icons = .{ .io = io, .app_dirs = &.{}, .icon_dirs = &.{dir}, .themes = &.{"hicolor"} };
    var cache: aerogel.utils.icons.AppIcons = .{ .allocator = alloc, .icons = &icons };
    defer cache.deinit();

    var streams = [_]audio.Playback{
        .{
            .index = 1,
            .label = "Player",
            .media = null,
            .icon_names = .{ "../etc/passwd", "/abs/icon", "player.desktop" },
            .volume = 50,
            .muted = false,
            .volume_writable = true,
        },
        .{
            .index = 2,
            .label = "Bad",
            .media = null,
            .icon_names = .{ "sub/icon", "a\\b", null },
            .volume = 50,
            .muted = false,
            .volume_writable = true,
        },
    };
    audio.resolvePlaybackIcons(&cache, &streams);
    try std.testing.expectEqualStrings("data:image/svg+xml;base64,PHN2Zy8+", streams[0].icon.?);
    try std.testing.expect(streams[1].icon == null);
}
