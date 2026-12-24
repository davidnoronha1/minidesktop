const std = @import("std");
const state = @import("../src/state.zig");
const Store = state.Store;
const Workspace = state.Workspace;
const Window = state.Window;

test "Store emits only changed keys and suppresses unchanged" {
    const alloc = std.testing.allocator;
    var store = try Store.init(alloc, std.testing.io);
    defer store.deinit();

    // Initially nothing changed from baseline.
    try std.testing.expect((try store.takePatchJson(alloc)) == null);

    // Update audio -> patch contains only "audio".
    try store.set(.audio, .{ .outputs = [0]bool{}, .inputs = [0]bool{} });
    const p1 = (try store.takePatchJson(alloc)).?;
    defer alloc.free(p1);
    try std.testing.expectEqualStrings(
        "{\"audio\":{\"outputs\":[],\"inputs\":[]}}",
        p1,
    );

    // Setting identical audio produces no patch.
    try store.set(.audio, .{ .outputs = [0]bool{}, .inputs = [0]bool{} });
    try std.testing.expect((try store.takePatchJson(alloc)) == null);

    // Setting audio to null produces {"audio":null}.
    try store.set(.audio, null);
    const p2 = (try store.takePatchJson(alloc)).?;
    defer alloc.free(p2);
    try std.testing.expectEqualStrings("{\"audio\":null}", p2);

    // Full state always has every key.
    const full = try store.fullStateJson(alloc);
    defer alloc.free(full);
    try std.testing.expectEqualStrings(
        "{\"workspaces\":[],\"windows\":[],\"tray\":[],\"audio\":null,\"backlight\":null,\"bluetooth\":null,\"keyboard\":null,\"power\":null,\"tailscale\":null,\"usage\":null,\"activity\":null}",
        full,
    );
}

test "Store suppresses A->B->A within coalesce window" {
    const alloc = std.testing.allocator;
    var store = try Store.init(alloc, std.testing.io);
    defer store.deinit();

    try store.set(.backlight, .{ .percent = 50 });
    try store.set(.backlight, null);
    try std.testing.expect((try store.takePatchJson(alloc)) == null);
}

test "Store coalesces workspaces and windows into one patch" {
    const alloc = std.testing.allocator;
    var store = try Store.init(alloc, std.testing.io);
    defer store.deinit();

    try store.set(.workspaces, &[_]Workspace{
        .{ .id = 1, .idx = 1, .name = null, .output = "eDP-1", .active = true, .focused = true },
    });
    try store.set(.windows, &[_]Window{
        .{ .id = 7, .title = "Term", .app_id = "foot", .icon = null, .focused = true, .workspace_id = 1 },
    });
    const patch = (try store.takePatchJson(alloc)).?;
    defer alloc.free(patch);
    try std.testing.expectEqualStrings(
        "{\"workspaces\":[{\"id\":1,\"idx\":1,\"name\":null,\"output\":\"eDP-1\",\"active\":true,\"focused\":true}],\"windows\":[{\"id\":7,\"title\":\"Term\",\"app_id\":\"foot\",\"icon\":null,\"focused\":true,\"workspace_id\":1}]}",
        patch,
    );
}
