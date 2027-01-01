const std = @import("std");
const niri = @import("niri");
const ipc = @import("niri").ipc;
const Model = @import("niri").model.Model;
const aerogel = @import("aerogel");
const TestApp = @import("md-shared").TestApp;

const io = std.testing.io;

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

    _ = try model.applyEventLine("{\"WindowLayoutsChanged\":{\"changes\":[[11,{\"pos_in_scrolling_layout\":[1,1],\"tile_size\":[1888.0,1014.0]}]]}}", null);
    try std.testing.expectEqual(@as(u32, 1888), model.windows.items[0].width);

    _ = try model.applyEventLine("{\"WindowClosed\":{\"id\":10}}", null);
    try std.testing.expectEqual(@as(usize, 1), model.windows.items.len);
}

/// Answers like niri: events on the first connection, then a reply to each action.
const FakeNiri = struct {
    server: std.Io.net.Server,
    requests: [14][128]u8 = @splat(@splat(0)),

    fn serve(self: *FakeNiri) !void {
        const events = try self.server.accept(io);
        defer events.close(io);
        for (&self.requests, 0..) |*request, i| {
            const stream = if (i == 0) events else try self.server.accept(io);
            defer if (i != 0) stream.close(io);
            var buf: [128]u8 = undefined;
            var reader = stream.reader(io, &buf);
            const line = (try reader.interface.takeDelimiter('\n')).?;
            @memcpy(request[0..line.len], line);
            var writer = stream.writer(io, &.{});
            try writer.interface.writeAll(if (i != 0) "{\"Ok\":\"Handled\"}\n" else
                \\{"Ok":"Handled"}
                \\{"WorkspacesChanged":{"workspaces":[{"id":1,"idx":1,"name":null,"output":"eDP-1","is_active":true,"is_focused":true}]}}
                \\{"WindowsChanged":{"windows":[{"id":7,"title":"Term","app_id":"foot","workspace_id":1,"is_focused":true,"layout":{"pos_in_scrolling_layout":null,"tile_size":[935.6,1014.0]}}]}}
                \\
            );
        }
    }
};

test "the capability publishes niri's state and passes commands on" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(io, ".", std.testing.allocator);
    defer std.testing.allocator.free(dir);
    const path = try std.fs.path.join(std.testing.allocator, &.{ dir, "niri.sock" });
    defer std.testing.allocator.free(path);
    const address: std.Io.net.UnixAddress = try .init(path);
    var fake: FakeNiri = .{ .server = try address.listen(io, .{}) };
    defer fake.server.deinit(io);
    const thread: std.Thread = try .spawn(.{}, FakeNiri.serve, .{&fake});

    var app: TestApp = undefined;
    try app.init();
    defer app.deinit();
    const icons: aerogel.utils.icons.Icons = .{ .io = io, .app_dirs = &.{}, .icon_dirs = &.{}, .themes = &.{} };
    var capability: niri.Niri = .{ .icons = &icons };
    try std.testing.expectError(error.NoNiri, capability.start(app.host("niri")));
    try app.env.put("NIRI_SOCKET", path);
    try capability.start(app.host("niri"));
    defer capability.stop();
    try app.loop.start();
    try app.waitFor(null, "niri.windows", true);
    try app.expectChannels(
        \\{"niri.workspaces":[{"id":1,"idx":1,"name":null,"output":"eDP-1","active":true,"focused":true}],"niri.windows":[{"id":7,"title":"Term","app_id":"foot","icon":null,"focused":true,"workspace_id":1,"pos":null,"width":936}]}
    );

    for ([_]niri.Niri.Command{ .{ .focus_workspace = 1 }, .{ .focus_window = 7 }, .{ .close_window = 7 }, .{ .maximize_window = 7 }, .overview }) |command| {
        try capability.run(command);
    }
    const actions = @import("../src/actions.zig");
    var shortcuts: actions.Shortcuts = .{};
    try shortcuts.start(app.host("shortcuts"));
    try shortcuts.run(.launcher);
    try shortcuts.run(.power_menu);
    var session: actions.Session = .{};
    try session.start(app.host("session"));
    for ([_]actions.Session.Command{ .lock, .@"suspend", .logout, .reboot, .poweroff }) |cmd| try session.run(cmd);
    thread.join();
    for ([_][]const u8{
        "\"EventStream\"",
        "{\"Action\":{\"FocusWorkspace\":{\"reference\":{\"Id\":1}}}}",
        "{\"Action\":{\"FocusWindow\":{\"id\":7}}}",
        "{\"Action\":{\"CloseWindow\":{\"id\":7}}}",
        "{\"Action\":{\"FocusWindow\":{\"id\":7}}}",
        "{\"Action\":{\"MaximizeColumn\":{}}}",
        "{\"Action\":{\"ToggleOverview\":{}}}",
        "{\"Action\":{\"Spawn\":{\"command\":[\"md-launch\"]}}}",
        "{\"Action\":{\"Spawn\":{\"command\":[\"md-bar\",\"--power\"]}}}",
        "{\"Action\":{\"Spawn\":{\"command\":[\"md-lock\",\"-f\"]}}}",
        "{\"Action\":{\"Spawn\":{\"command\":[\"loginctl\",\"suspend\"]}}}",
        "{\"Action\":{\"Spawn\":{\"command\":[\"niri\",\"msg\",\"action\",\"quit\",\"-s\"]}}}",
        "{\"Action\":{\"Spawn\":{\"command\":[\"loginctl\",\"reboot\"]}}}",
        "{\"Action\":{\"Spawn\":{\"command\":[\"loginctl\",\"poweroff\"]}}}",
    }, &fake.requests) |expected, *request| {
        try std.testing.expectEqualStrings(expected, std.mem.sliceTo(request, 0));
    }
}

test "an action doesn't wait for a niri that never answers" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(io, ".", std.testing.allocator);
    defer std.testing.allocator.free(dir);
    const path = try std.fs.path.join(std.testing.allocator, &.{ dir, "niri.sock" });
    defer std.testing.allocator.free(path);
    const address: std.Io.net.UnixAddress = try .init(path);
    var silent = try address.listen(io, .{});
    defer silent.deinit(io);
    try std.testing.expectError(error.NoReply, ipc.sendAction(io, path, .{ .ToggleOverview = ipc.NoArgs{} }));
}
