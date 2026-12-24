const std = @import("std");
const spec = @import("../src/spec.zig");
const Mode = spec.Mode;
const FormFieldKind = spec.FormFieldKind;
const parseArgs = spec.parseArgs;
const formatJoined = spec.formatJoined;
const parseProgressLine = spec.parseProgressLine;

test "parse info with common options and equals syntax" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const args = &[_][]const u8{
        "--info",
        "--title=Notice",
        "--text",
        "Done!",
        "--width",
        "320",
        "--height=120",
        "--timeout",
        "5",
        "--no-markup",
    };
    const res = try parseArgs(arena, args);
    try std.testing.expect(res == .spec);
    const s = res.spec;
    try std.testing.expectEqual(Mode.info, s.mode);
    try std.testing.expectEqualStrings("Notice", s.title.?);
    try std.testing.expectEqualStrings("Done!", s.text.?);
    try std.testing.expectEqual(@as(?i32, 320), s.width);
    try std.testing.expectEqual(@as(?i32, 120), s.height);
    try std.testing.expectEqual(@as(?u32, 5), s.timeout);
}

test "parse all modes" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const cases = [_]struct { arg: []const u8, mode: Mode }{
        .{ .arg = "--password", .mode = .password },
        .{ .arg = "--entry", .mode = .entry },
        .{ .arg = "--question", .mode = .question },
        .{ .arg = "--info", .mode = .info },
        .{ .arg = "--warning", .mode = .warning },
        .{ .arg = "--error", .mode = .err },
        .{ .arg = "--progress", .mode = .progress },
        .{ .arg = "--file-selection", .mode = .file_selection },
    };
    for (cases) |c| {
        const args = &[_][]const u8{c.arg};
        const res = try parseArgs(arena, args);
        try std.testing.expect(res == .spec);
        try std.testing.expectEqual(c.mode, res.spec.mode);
    }
}

test "parse password sensitivity" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const pw = (try parseArgs(arena, &.{ "--password", "--text", "Enter pw" })).spec;
    try std.testing.expect(pw.hasSensitiveOutput());

    const entry_plain = (try parseArgs(arena, &.{ "--entry", "--entry-text", "hi" })).spec;
    try std.testing.expect(!entry_plain.hasSensitiveOutput());

    const entry_hidden = (try parseArgs(arena, &.{ "--entry", "--hide-text" })).spec;
    try std.testing.expect(entry_hidden.hasSensitiveOutput());
}

test "parse entry options" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const res = try parseArgs(arena, &.{ "--title", "Name", "--entry", "--text", "Your name?", "--entry-text", "Alice", "--hide-text" });
    const s = res.spec;
    try std.testing.expectEqual(Mode.entry, s.mode);
    try std.testing.expectEqualStrings("Name", s.title.?);
    try std.testing.expectEqualStrings("Your name?", s.text.?);
    try std.testing.expectEqualStrings("Alice", s.entry_text.?);
    try std.testing.expect(s.hide_text);
}

test "parse question options" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const s = (try parseArgs(arena, &.{ "--question", "--text", "Sure?", "--ok-label", "Yep", "--cancel-label", "Nope" })).spec;
    try std.testing.expectEqual(Mode.question, s.mode);
    try std.testing.expectEqualStrings("Sure?", s.text.?);
    try std.testing.expectEqualStrings("Yep", s.ok_label.?);
    try std.testing.expectEqualStrings("Nope", s.cancel_label.?);
}

test "parse progress options and clamping" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const s = (try parseArgs(arena, &.{ "--progress", "--text", "Working", "--percentage", "150", "--pulsate", "--auto-close", "--no-cancel" })).spec;
    try std.testing.expectEqual(Mode.progress, s.mode);
    try std.testing.expectEqual(@as(u8, 100), s.percentage);
    try std.testing.expect(s.pulsate);
    try std.testing.expect(s.auto_close);
    try std.testing.expect(s.no_cancel);

    const s2 = (try parseArgs(arena, &.{ "--progress", "--percentage", "-10" })).spec;
    try std.testing.expectEqual(@as(u8, 0), s2.percentage);
}

test "parse file-selection options" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const s = (try parseArgs(arena, &.{
        "--file-selection",
        "--directory",
        "--save",
        "--multiple",
        "--separator",
        ",",
        "--filename",
        "/tmp/out.zip",
        "--confirm-overwrite",
    })).spec;
    try std.testing.expectEqual(Mode.file_selection, s.mode);
    try std.testing.expect(s.directory);
    try std.testing.expect(s.save);
    try std.testing.expect(s.multiple);
    try std.testing.expect(s.confirm_overwrite);
    try std.testing.expectEqualStrings(",", s.separator);
    try std.testing.expectEqualStrings("/tmp/out.zip", s.filename.?);
}

test "parse forms preserves field order and pairs combo values" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const s = (try parseArgs(arena, &.{
        "--forms",
        "--text",
        "Create archive",
        "--add-entry",
        "Name",
        "--add-combo",
        "Format",
        "--combo-values",
        "zip|tar.gz|7z",
        "--add-password",
        "Passphrase",
        "--add-combo",
        "Level",
        "--combo-values",
        "fast|best",
        "--separator",
        "::",
    })).spec;
    try std.testing.expectEqual(Mode.forms, s.mode);
    try std.testing.expectEqualStrings("::", s.separator);
    try std.testing.expect(s.hasSensitiveOutput());
    try std.testing.expectEqual(@as(usize, 4), s.form_fields.len);

    try std.testing.expectEqual(FormFieldKind.entry, s.form_fields[0].kind);
    try std.testing.expectEqualStrings("Name", s.form_fields[0].label);

    try std.testing.expectEqual(FormFieldKind.combo, s.form_fields[1].kind);
    try std.testing.expectEqualStrings("Format", s.form_fields[1].label);
    try std.testing.expectEqual(@as(usize, 3), s.form_fields[1].combo_values.len);
    try std.testing.expectEqualStrings("zip", s.form_fields[1].combo_values[0]);
    try std.testing.expectEqualStrings("tar.gz", s.form_fields[1].combo_values[1]);
    try std.testing.expectEqualStrings("7z", s.form_fields[1].combo_values[2]);

    try std.testing.expectEqual(FormFieldKind.password, s.form_fields[2].kind);
    try std.testing.expectEqualStrings("Passphrase", s.form_fields[2].label);

    try std.testing.expectEqual(FormFieldKind.combo, s.form_fields[3].kind);
    try std.testing.expectEqualStrings("Level", s.form_fields[3].label);
    try std.testing.expectEqual(@as(usize, 2), s.form_fields[3].combo_values.len);
    try std.testing.expectEqualStrings("best", s.form_fields[3].combo_values[1]);
}

test "unknown option error names the option" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const r1 = try parseArgs(arena, &.{ "--info", "--calendar" });
    try std.testing.expect(r1 == .err);
    try std.testing.expect(std.mem.indexOf(u8, r1.err, "--calendar") != null);

    const r2 = try parseArgs(arena, &.{ "--list=foo", "--info" });
    try std.testing.expect(r2 == .err);
    try std.testing.expect(std.mem.indexOf(u8, r2.err, "--list") != null);

    const r3 = try parseArgs(arena, &.{"-z"});
    try std.testing.expect(r3 == .err);
    try std.testing.expect(std.mem.indexOf(u8, r3.err, "-z") != null);
}

test "conflicting modes and mismatched options error loudly" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    try std.testing.expect((try parseArgs(arena, &.{ "--info", "--error" })) == .err);
    try std.testing.expect((try parseArgs(arena, &.{ "--title", "no mode" })) == .err);
    try std.testing.expect((try parseArgs(arena, &.{ "--info", "--hide-text" })) == .err);
    try std.testing.expect((try parseArgs(arena, &.{ "--info", "--separator", "," })) == .err);
    try std.testing.expect((try parseArgs(arena, &.{ "--entry", "--ok-label", "Go" })) == .err);
    try std.testing.expect((try parseArgs(arena, &.{ "--file-selection", "--text", "bad" })) == .err);
    try std.testing.expect((try parseArgs(arena, &.{"--forms"})) == .err);
    try std.testing.expect((try parseArgs(arena, &.{ "--forms", "--add-entry", "a", "--combo-values", "x|y" })) == .err);
    try std.testing.expect((try parseArgs(arena, &.{ "--info", "--width", "abc" })) == .err);
    try std.testing.expect((try parseArgs(arena, &.{ "--info", "--timeout", "-2" })) == .err);
}

test "formatJoined" {
    const alloc = std.testing.allocator;

    const line = try formatJoined(alloc, &.{"secret"}, "|");
    defer alloc.free(line);
    try std.testing.expectEqualStrings("secret\n", line);

    const def_sep = try formatJoined(alloc, &.{ "alice", "zip", "hunter2" }, "|");
    defer alloc.free(def_sep);
    try std.testing.expectEqualStrings("alice|zip|hunter2\n", def_sep);

    const custom_sep = try formatJoined(alloc, &.{ "/a/b", "/c/d" }, "\n");
    defer alloc.free(custom_sep);
    try std.testing.expectEqualStrings("/a/b\n/c/d\n", custom_sep);

    const empty_mid = try formatJoined(alloc, &.{ "one", "", "three" }, "::");
    defer alloc.free(empty_mid);
    try std.testing.expectEqualStrings("one::::three\n", empty_mid);
}

test "parseProgressLine" {
    switch (parseProgressLine("42")) {
        .percent => |p| try std.testing.expectEqual(@as(f64, 42.0), p),
        else => return error.TestUnexpectedResult,
    }
    switch (parseProgressLine("  75.5\r")) {
        .percent => |p| try std.testing.expectEqual(@as(f64, 75.5), p),
        else => return error.TestUnexpectedResult,
    }
    switch (parseProgressLine("120")) {
        .percent => |p| try std.testing.expectEqual(@as(f64, 100.0), p),
        else => return error.TestUnexpectedResult,
    }
    switch (parseProgressLine("-5")) {
        .percent => |p| try std.testing.expectEqual(@as(f64, 0.0), p),
        else => return error.TestUnexpectedResult,
    }
    switch (parseProgressLine("# Extracting files...\r")) {
        .text => |t| try std.testing.expectEqualStrings("Extracting files...", t),
        else => return error.TestUnexpectedResult,
    }
    switch (parseProgressLine("#")) {
        .text => |t| try std.testing.expectEqualStrings("", t),
        else => return error.TestUnexpectedResult,
    }
    try std.testing.expect(parseProgressLine("   ") == .none);
    try std.testing.expect(parseProgressLine("garbage") == .none);
}

test "--frontend is accepted and ignored" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    try std.testing.expect((try parseArgs(arena, &.{ "--frontend", "gtk", "--info" })) == .spec);
    try std.testing.expect((try parseArgs(arena, &.{ "--frontend=web", "--info" })) == .spec);

    const bad = try parseArgs(arena, &.{ "--frontend", "motif", "--info" });
    try std.testing.expect(std.mem.indexOf(u8, bad.err, "--frontend") != null);
}
