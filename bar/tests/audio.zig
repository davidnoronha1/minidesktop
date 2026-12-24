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
    try std.testing.expect(!isRelevantPactlEvent("Event 'new' on source-output #3"));
    try std.testing.expect(!isRelevantPactlEvent("Event 'new' on client #12"));
}
