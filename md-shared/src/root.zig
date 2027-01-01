//! Linux capabilities compiled into the consuming Aerogel app.
pub const apps = @import("apps.zig");
pub const chat = @import("chat.zig");
pub const provider = @import("provider.zig");
pub const desktop = @import("desktop_actions.zig");
pub const Dialog = @import("dialog.zig").Dialog;
pub const Picker = @import("picker.zig").Picker;
pub const Files = @import("files.zig").Files;
pub const windows = @import("windows.zig");
pub const tabs = @import("tabs.zig");
pub const clipboard = @import("clipboard.zig");
pub const open = @import("open.zig");
pub const ChatWindowCap = @import("chat_window.zig").ChatWindowCap;
pub const launcher = @import("launcher.zig");
pub const thumbnails = @import("thumbnails.zig");
pub const TestApp = @import("test_app.zig").TestApp;

test {
    _ = @import("files.zig");
    _ = @import("desktop_actions.zig");
    _ = @import("picker.zig");
    _ = @import("chat.zig");
    _ = windows;
    _ = clipboard;
    _ = open;
    _ = @import("chat_window.zig");
    _ = launcher;
}

const std = @import("std");

test "picker reports unavailable separately from cancellation and echoes the request id" {
    var app: TestApp = undefined;
    try app.init();
    defer app.deinit();
    var picker: Picker = .{ .tools = &.{} };
    try picker.start(app.host("choose"));
    defer picker.stop();
    try picker.run(.{ .pickFolder = .{ .id = 7 } });
    picker.future.?.await(std.testing.io);
    const result = app.outbox.frames.items[0].data;
    try std.testing.expect(std.mem.indexOf(u8, result, "choose.result") != null);
    try std.testing.expect(std.mem.indexOf(u8, result, "PickerUnavailable") != null);
    try std.testing.expect(std.mem.indexOf(u8, result, "\"id\":7") != null);
}

test "chat isolates history, reports provider failures and drains requests on stop" {
    var app: TestApp = undefined;
    try app.init();
    defer app.deinit();
    var cap: chat.Capability = .{ .instructions = "test", .initial_prompt = "hi", .initial_answer = "hello" };
    try cap.start(app.host("ai"));
    defer cap.stop();
    const a = std.testing.allocator;
    try std.testing.expectError(error.EmptyPrompt, cap.run(a, .{ .send = .{ .prompt = " " } }));
    _ = try cap.run(a, .{ .send = .{ .id = 5, .prompt = "query" } });
    cap.future.?.await(std.testing.io);
    try std.testing.expectEqual(2, cap.history.items.len);
    const result = app.outbox.frames.items[0].data;
    try std.testing.expect(std.mem.indexOf(u8, result, "ai.error") != null);
    try std.testing.expect(std.mem.indexOf(u8, result, "MissingNvidiaApiKey") != null);
    _ = try cap.run(a, .{ .cancel = .{ .id = 4 } });
    try std.testing.expect(cap.future != null);
    _ = try cap.run(a, .{ .cancel = .{ .id = 5 } });
    try std.testing.expect(cap.future == null);
    _ = try cap.run(a, .{ .send = .{ .prompt = "another" } });
}
