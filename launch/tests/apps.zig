const std = @import("std");
const apps = @import("md-shared").apps;
const testing = std.testing;

const foot =
    \\[Desktop Entry]
    \\Type=Application
    \\Name=Foot
    \\GenericName=Terminal
    \\Keywords=shell;prompt;
    \\Exec=foot
    \\Icon=foot
    \\Actions=new;missing;
    \\
    \\[Desktop Action new]
    \\Name=New window
    \\Exec=foot --new
;

fn entry(exec: []const u8) apps.Entry {
    return .{ .id = "x.desktop", .name = "The App", .generic = "", .keywords = "", .icon = "app-icon", .exec = exec, .path = "", .terminal = false };
}

fn expectCommand(expected: []const []const u8, e: apps.Entry, terminal: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const argv = try apps.commandLine(arena.allocator(), e, terminal);
    try testing.expectEqual(expected.len, argv.len);
    for (expected, argv) |want, got| try testing.expectEqualStrings(want, got);
}

test "parseEntry reads the application's own section" {
    const e = apps.parseEntry("foot.desktop", foot, "niri").?;
    try testing.expectEqualStrings("Foot", e.name);
    try testing.expectEqualStrings("Terminal", e.generic);
    try testing.expectEqualStrings("shell;prompt;", e.keywords);
    try testing.expectEqualStrings("foot", e.exec);
    try testing.expect(!e.terminal);
}

test "parseAction reads one of the application's actions" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const app = apps.parseEntry("foot.desktop", foot, "").?;
    const action = (try apps.parseAction(arena.allocator(), app, foot, "new")).?;
    try testing.expectEqualStrings("foot.desktop:new", action.id);
    try testing.expectEqualStrings("Foot", action.action_of);
    try testing.expectEqualStrings("New window", action.name);
    try testing.expectEqualStrings("foot", action.icon);
    try expectCommand(&.{ "foot", "--new" }, action, "");
    try testing.expect(try apps.parseAction(arena.allocator(), app, foot, "missing") == null);
}

test "parseEntry leaves out what this desktop should not show" {
    const base = "[Desktop Entry]\nType=Application\nName=A\nExec=a\n";
    try testing.expect(apps.parseEntry("a", base, "niri") != null);
    for ([_][]const u8{ "NoDisplay=true", "Hidden=true", "OnlyShowIn=GNOME;KDE;", "NotShowIn=niri;" }) |line| {
        const text = try std.mem.concat(testing.allocator, u8, &.{ base, line });
        defer testing.allocator.free(text);
        try testing.expect(apps.parseEntry("a", text, "niri") == null);
    }
    try testing.expect(apps.parseEntry("a", base ++ "OnlyShowIn=GNOME;niri;", "sway:niri") != null);
    try testing.expect(apps.parseEntry("a", "[Desktop Entry]\nType=Link\nName=A\nExec=a\n", "") == null);
    try testing.expect(apps.parseEntry("a", "[Desktop Entry]\nType=Application\nName=A\n", "") == null);
}

test "regenerated Chromium viewer shortcuts cannot bypass Aerogel" {
    const header = "[Desktop Entry]\nType=Application\nName=";
    const direct = "\nExec=chromium --user-data-dir=/home/test/aerogel/daemon-browser --app-id=abc";
    const id = "chrome-abc-Default.desktop";
    const include = apps.includeApplication;
    try testing.expect(!include(apps.parseEntry(id, header ++ "Font Viewer" ++ direct, "").?));
    try testing.expect(!include(apps.parseEntry(id, header ++ "md-image-viewer" ++ direct, "").?));
    try testing.expect(!include(apps.parseEntry(id, header ++ "md-pdf" ++ direct, "").?));
    try testing.expect(!include(apps.parseEntry(id, header ++ "Screen Recorder" ++ direct, "").?));
    try testing.expect(include(apps.parseEntry(id, header ++ "Other" ++ direct, "").?));
    try testing.expect(include(apps.parseEntry(id, header ++ "Font Viewer\nExec=chromium --app-id=abc", "").?));
    try testing.expect(include(apps.parseEntry("md-font.desktop", header ++ "Font Viewer\nExec=md-font %F", "").?));
}

test "commandLine drops field codes for files" {
    try expectCommand(&.{ "code", "--new-window" }, entry("code --new-window %F"), "");
    try expectCommand(&.{ "/opt/my app/run", "--handle-uri" }, entry("\"/opt/my app/run\" --handle-uri %u"), "");
}

test "commandLine undoes quoting and escapes" {
    try expectCommand(&.{ "sh", "-c", "echo \"$HOME\" 100%" }, entry("sh -c \"echo \\\\\"\\\\$HOME\\\\\" 100%\""), "");
    try expectCommand(&.{ "a", "", "50%", "The App" }, entry("a \"\" 50%% %c"), "");
    try expectCommand(&.{ "a", "--icon", "app-icon", "b" }, entry("a %i b"), "");
}

test "commandLine runs terminal applications in a terminal" {
    var e = entry("htop");
    e.terminal = true;
    try expectCommand(&.{ "foot", "-e", "htop" }, e, "");
    try expectCommand(&.{ "alacritty", "-e", "htop" }, e, "alacritty");
}

test "commandLine refuses a broken Exec" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    for ([_][]const u8{ "\"never closed", "%U", "a %" }) |exec| {
        try testing.expectError(error.InvalidExec, apps.commandLine(arena.allocator(), entry(exec), ""));
    }
}

test "Apps: the first directory wins, and uses are counted and kept" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = testing.io;

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "home/applications/sub");
    try tmp.dir.createDirPath(io, "system/applications");
    const hidden = "[Desktop Entry]\nType=Application\nName=H\nExec=h\nNoDisplay=true\n";
    try tmp.dir.writeFile(io, .{ .sub_path = "home/applications/hidden.desktop", .data = hidden });
    try tmp.dir.writeFile(io, .{ .sub_path = "system/applications/hidden.desktop", .data = foot });
    try tmp.dir.writeFile(io, .{ .sub_path = "home/applications/sub/foot.desktop", .data = foot });
    try tmp.dir.writeFile(io, .{ .sub_path = "system/applications/gone.desktop", .data = "[Desktop Entry]\nType=Application\nName=G\nExec=g\nTryExec=/no/such/program\n" });
    const root = try tmp.dir.realPathFileAlloc(io, ".", arena);

    var env: std.process.Environ.Map = .init(arena);
    try env.put("XDG_DATA_HOME", try std.fs.path.join(arena, &.{ root, "home" }));
    try env.put("XDG_DATA_DIRS", try std.fs.path.join(arena, &.{ root, "system" }));

    var first: apps.Apps = try .init(arena, io, &env, "test");
    try first.load();
    try testing.expect(first.get("hidden.desktop") == null);
    try testing.expect(first.get("gone.desktop") == null);
    try testing.expectEqualStrings("Foot", first.get("sub-foot.desktop").?.name);
    try testing.expectEqualStrings("New window", first.get("sub-foot.desktop:new").?.name);
    try testing.expect(first.get("hidden.desktop:new") == null);
    try testing.expectError(error.UnknownApplication, first.launch(arena, "hidden.desktop"));

    try first.countUse("sub-foot.desktop");
    try first.countUse("sub-foot.desktop");
    var second: apps.Apps = try .init(arena, io, &env, "test");
    try second.load();
    try testing.expectEqual(2, second.usage.map.get("sub-foot.desktop").?);
}
