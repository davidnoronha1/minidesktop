const std = @import("std");
const proxy_cfg = @import("../src/proxy_cfg.zig");
const bar_height = proxy_cfg.bar_height;
const default_app_id = proxy_cfg.default_app_id;
const formatWidgetConfig = proxy_cfg.formatWidgetConfig;
const formatBrowserWrapper = proxy_cfg.formatBrowserWrapper;
const configPath = proxy_cfg.configPath;
const schema = @import("proxy_schema");

test "formatWidgetConfig is one rule for the bar" {
    const allocator = std.testing.allocator;
    const text = try formatWidgetConfig(allocator, default_app_id, "/run/a \"b\".sock");
    defer allocator.free(text);
    const parsed = try std.json.parseFromSlice(schema.File, allocator, text, .{});
    defer parsed.deinit();

    try std.testing.expectEqual(@as(usize, 1), parsed.value.widgets.len);
    const bar = parsed.value.widgets[0];
    try std.testing.expectEqualStrings(default_app_id, bar.app_id);
    try std.testing.expectEqual(schema.Layer.top, bar.layer);
    try std.testing.expectEqualSlices(schema.Edge, &.{ .top, .left, .right }, bar.anchor);
    try std.testing.expectEqual(schema.Size{ .width = 0, .height = bar_height }, bar.size);
    try std.testing.expectEqual(@as(i32, bar_height), bar.exclusive);
    try std.testing.expectEqual(schema.Keyboard.none, bar.keyboard);
    try std.testing.expectEqualStrings("/run/a \"b\".sock", bar.control.?);
    try std.testing.expectEqualStrings("00000000", bar.keys[0].to);
    try std.testing.expectEqualStrings("1e1e2eff", bar.keys[1].to);
}

test "formatBrowserWrapper quotes paths with spaces and omits shell" {
    const w = try formatBrowserWrapper(std.testing.allocator, "/opt/my proxy/md-layer-proxy", "/tmp/a \"b\".conf");
    defer std.testing.allocator.free(w);
    try std.testing.expectEqualStrings(
        "\"/opt/my proxy/md-layer-proxy\" --config \"/tmp/a \\\"b\\\".conf\" --",
        w,
    );
}

test "configPath uses XDG_DATA_HOME under aerogel data folder" {
    var env = std.process.Environ.Map.init(std.testing.allocator);
    defer env.deinit();
    try env.put("HOME", "/home/test");
    try env.put("XDG_DATA_HOME", "/tmp/xdg-data");

    const path = try configPath(std.testing.allocator, &env);
    defer std.testing.allocator.free(path);
    try std.testing.expectEqualStrings("/tmp/xdg-data/aerogel/md-bar/layer-proxy.json", path);
}

test "configPath falls back to HOME/.local/share" {
    var env = std.process.Environ.Map.init(std.testing.allocator);
    defer env.deinit();
    try env.put("HOME", "/home/test");

    const path = try configPath(std.testing.allocator, &env);
    defer std.testing.allocator.free(path);
    try std.testing.expectEqualStrings("/home/test/.local/share/aerogel/md-bar/layer-proxy.json", path);
}
