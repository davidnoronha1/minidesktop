const std = @import("std");
const niri = @import("../src/niri.zig");
const Model = niri.Model;
const NoArgs = niri.NoArgs;
const sendAction = niri.sendAction;

test "niri Model handles workspace and window events" {
    const alloc = std.testing.allocator;
    var model = Model.init(alloc);
    defer model.deinit();

    _ = try model.applyEventLine("{\"Ok\":\"Handled\"}", null);
    try std.testing.expectEqual(@as(usize, 0), model.workspaces.items.len);

    const d1 = try model.applyEventLine(
        "{\"WorkspacesChanged\":{\"workspaces\":[{\"id\":2,\"idx\":2,\"name\":null,\"output\":\"eDP-1\",\"is_active\":false,\"is_focused\":false},{\"id\":1,\"idx\":1,\"name\":null,\"output\":\"eDP-1\",\"is_active\":true,\"is_focused\":true}]}}",
        null,
    );
    try std.testing.expect(d1.workspaces);
    try std.testing.expectEqual(@as(u64, 1), model.workspaces.items[0].id);
    try std.testing.expectEqual(@as(u64, 2), model.workspaces.items[1].id);

    const d2 = try model.applyEventLine(
        "{\"WorkspaceActivated\":{\"id\":2,\"focused\":true}}",
        null,
    );
    try std.testing.expect(d2.workspaces);
    try std.testing.expect(!model.workspaces.items[0].active);
    try std.testing.expect(!model.workspaces.items[0].focused);
    try std.testing.expect(model.workspaces.items[1].active);
    try std.testing.expect(model.workspaces.items[1].focused);

    const d3 = try model.applyEventLine(
        "{\"WindowOpenedOrChanged\":{\"window\":{\"id\":10,\"title\":\"Foot\",\"app_id\":\"foot\",\"workspace_id\":2,\"is_focused\":true,\"layout\":{\"pos_in_scrolling_layout\":[2,1]}}}}",
        null,
    );
    try std.testing.expect(d3.windows);
    try std.testing.expectEqual(@as(usize, 1), model.windows.items.len);
    try std.testing.expectEqualStrings("Foot", model.windows.items[0].title);

    _ = try model.applyEventLine(
        "{\"WindowOpenedOrChanged\":{\"window\":{\"id\":11,\"title\":\"Zed\",\"app_id\":\"dev.zed.Zed\",\"workspace_id\":2,\"is_focused\":false,\"layout\":{\"pos_in_scrolling_layout\":[1,1]}}}}",
        null,
    );
    try std.testing.expectEqual(@as(u64, 11), model.windows.items[0].id);
    try std.testing.expectEqual(@as(u64, 10), model.windows.items[1].id);

    _ = try model.applyEventLine("{\"WindowFocusChanged\":{\"id\":11}}", null);
    try std.testing.expect(model.windows.items[0].focused);
    try std.testing.expect(!model.windows.items[1].focused);

    _ = try model.applyEventLine("{\"WindowClosed\":{\"id\":10}}", null);
    try std.testing.expectEqual(@as(usize, 1), model.windows.items.len);
}

test "sendAction's request is what niri expects" {
    var buf: [128]u8 = undefined;
    var out: std.Io.Writer = .fixed(&buf);
    try std.json.Stringify.value(.{ .Action = .{ .ToggleOverview = NoArgs{} } }, .{}, &out);
    try std.testing.expectEqualStrings("{\"Action\":{\"ToggleOverview\":{}}}", out.buffered());
}
