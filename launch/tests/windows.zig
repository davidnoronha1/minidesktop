const std = @import("std");
const windows = @import("../src/windows.zig");
const testing = std.testing;

test "filters launcher windows" {
    try testing.expect(windows.isLauncherWindow("md-launch"));
    try testing.expect(windows.isLauncherWindow("chrome-localhost__md-launch-Default"));
    try testing.expect(!windows.isLauncherWindow("chromium"));
    try testing.expect(!windows.isLauncherWindow("foot"));
}

test "parses, enriches, filters and sorts niri windows" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();

    const workspaces_json =
        \\{"Ok":{"Workspaces":[
        \\  {"id":10,"idx":1,"name":"code","output":"eDP-1"},
        \\  {"id":20,"idx":2,"name":null,"output":"eDP-1"}
        \\]}}
    ;
    const windows_json =
        \\{"Ok":{"Windows":[
        \\  {"id":1,"title":"Older","app_id":"foot","workspace_id":20,"is_focused":false,"layout":{"pos_in_scrolling_layout":[1,1]},"focus_timestamp":{"secs":100,"nanos":0}},
        \\  {"id":2,"title":"Launcher","app_id":"md-launch","workspace_id":10,"is_focused":false,"layout":{"pos_in_scrolling_layout":[1,1]},"focus_timestamp":{"secs":999,"nanos":0}},
        \\  {"id":3,"title":"Web","app_id":"chromium","workspace_id":10,"is_focused":false,"layout":{"pos_in_scrolling_layout":[2,1]},"focus_timestamp":{"secs":200,"nanos":5}},
        \\  {"id":4,"title":"Editor","app_id":"foot","workspace_id":10,"is_focused":true,"layout":{"pos_in_scrolling_layout":[1,1]},"focus_timestamp":{"secs":150,"nanos":0}},
        \\  {"id":5,"title":"NoTs","app_id":"org.gnome.Nautilus","workspace_id":20,"is_focused":false,"layout":{"pos_in_scrolling_layout":[2,1]}}
        \\]}}
    ;

    const list = try windows.buildWindowList(arena.allocator(), windows_json, workspaces_json);
    try testing.expectEqual(@as(usize, 4), list.len);

    // Focused first, then most recent focus_timestamp, then older timestamp, then no timestamp.
    try testing.expectEqual(@as(u64, 4), list[0].id);
    try testing.expectEqualStrings("code", list[0].workspace);
    try testing.expect(list[0].focused);

    try testing.expectEqual(@as(u64, 3), list[1].id);
    try testing.expectEqualStrings("chromium", list[1].appId);
    try testing.expectEqualStrings("code", list[1].workspace);

    try testing.expectEqual(@as(u64, 1), list[2].id);
    try testing.expectEqualStrings("2", list[2].workspace);
    try testing.expectEqual(@as(?u64, 2), list[2].workspaceIdx);

    try testing.expectEqual(@as(u64, 5), list[3].id);

    // A search goes to the browser, not to the focused window.
    const browserWindow = @import("../src/host.zig").browserWindow;
    try testing.expectEqual(@as(?u64, 3), browserWindow(list, "chromium.desktop", ""));
    try testing.expectEqual(@as(?u64, 3), browserWindow(list, "org.chromium.Chromium.desktop", "Chromium"));
    try testing.expectEqual(@as(?u64, null), browserWindow(list, "firefox.desktop", ""));
    try testing.expectEqual(@as(?u64, null), browserWindow(list, "", ""));
}

test "missing NIRI_SOCKET reports unavailable cleanly" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();

    var apps = try @import("md-shared").apps.Apps.init(arena.allocator(), testing.io, &std.process.Environ.Map.init(arena.allocator()), null);
    var cap: windows.WindowsCap = .{ .apps = &apps };
    const raw = try cap.run(arena.allocator(), .{ .list = .{} });
    try testing.expectEqualStrings("{\"available\":false,\"windows\":[]}", raw.text);
    try testing.expectError(error.NoNiri, cap.run(arena.allocator(), .{ .focus = .{ .id = 1 } }));
    try testing.expectError(error.NoNiri, cap.run(arena.allocator(), .{ .close = .{ .id = 1 } }));
}
