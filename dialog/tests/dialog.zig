const std = @import("std");
const dialog_mod = @import("../src/dialog.zig");
const Host = dialog_mod.Host;
const spec = @import("../src/spec.zig");

fn testHost(dialog_spec: spec.DialogSpec) Host {
    return Host.init(std.testing.allocator, std.testing.io, dialog_spec);
}

fn freeInput(host: *Host) void {
    host.progress_text.deinit(host.allocator);
    host.line.deinit(host.allocator);
    for (host.step_arenas.items) |arena| arena.deinit();
    host.step_arenas.deinit(host.allocator);
    host.steps.deinit(host.allocator);
    for (host.output.items) |line| host.allocator.free(line);
    host.output.deinit(host.allocator);
}

test "progress: output lines keep their spaces, and are valid UTF-8" {
    var host = testHost(.{ .mode = .progress });
    defer freeInput(&host);

    host.progressInput("|   indented\n|\n| 50\n| a\xffb\n");
    try std.testing.expectEqual(4, host.output.items.len);
    try std.testing.expectEqualStrings("  indented", host.output.items[0]);
    try std.testing.expectEqualStrings("", host.output.items[1]);
    try std.testing.expectEqualStrings("a\u{fffd}b", host.output.items[3]);
    try std.testing.expectEqual(0, host.progress.percent);
}

test "progress: --auto-close ends at 100, ignoring the rest" {
    var host = testHost(.{ .mode = .progress, .auto_close = true });
    defer freeInput(&host);

    host.progressInput("# Hello\n25\n100\n# Ignored\n");
    try std.testing.expectEqualStrings("Hello", host.progress.text.?);
    try std.testing.expectEqual(100, host.progress.percent);
    try std.testing.expect(host.outcome.? == .ok);
}

test "progress: end of input waits for OK" {
    var host = testHost(.{ .mode = .progress });
    defer freeInput(&host);

    host.progressInput("# Working\n40"); // no trailing newline
    host.progressEnd();
    try std.testing.expectEqualStrings("Working", host.progress.text.?);
    try std.testing.expect(host.progress.done);
    try std.testing.expect(host.outcome == null);
}

test "progress: lines in pieces, and one that is too long" {
    var host = testHost(.{ .mode = .progress });
    defer freeInput(&host);

    for ([_][]const u8{ "# Hel", "lo", "\n2", "5\n# " }) |piece| host.progressInput(piece);
    try std.testing.expectEqualStrings("Hello", host.progress.text.?);
    try std.testing.expectEqual(25, host.progress.percent);

    const long: [4093]u8 = @splat('y');
    for (0..3) |_| host.progressInput(&long);
    host.progressInput("\n30");
    try std.testing.expectEqualStrings("Hello", host.progress.text.?);
    for ([_][]const u8{ "\n# ", &long, "\n" }) |piece| host.progressInput(piece);
    try std.testing.expectEqual(30, host.progress.percent);
    try std.testing.expectEqual(4093, host.progress.text.?.len);
}

test "progress: a regular file is read to its end" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    // Longer than one read.
    const lines: [2000][7]u8 = @splat("# Line\n".*);
    try tmp.dir.writeFile(io, .{ .sub_path = "input", .data = @as(*const [14000]u8, @ptrCast(&lines)) ++ "70\n# Last" });
    const file = try tmp.dir.openFile(io, "input", .{});
    defer file.close(io);

    var host = testHost(.{ .mode = .progress });
    defer freeInput(&host);
    host.input = file.handle;
    host.readInput();
    try std.testing.expectEqualStrings("Line", host.progress.text.?);
    while (host.input != null) host.readInput();
    try std.testing.expectEqualStrings("Last", host.progress.text.?);
    try std.testing.expect(host.progress.done);
}

test "output: which values are printed" {
    const values = [_][]const u8{ "alice", "s3cr3t" };
    const forms = testHost(.{ .mode = .forms, .separator = "::" });
    const all = (try forms.formatOutput(&values)).?;
    defer std.testing.allocator.free(all);
    try std.testing.expectEqualStrings("alice::s3cr3t\n", all);

    const entry = testHost(.{ .mode = .entry });
    const first = (try entry.formatOutput(&values)).?;
    defer std.testing.allocator.free(first);
    try std.testing.expectEqualStrings("alice\n", first);

    const info = testHost(.{ .mode = .info });
    try std.testing.expect(try info.formatOutput(&values) == null);
}

test "progress: steps are added, and replaced by name" {
    var host = testHost(.{ .mode = .progress });
    defer freeInput(&host);

    host.progressInput("{\"step\":\"a\",\"label\":\"A\"}\n{\"step\":\"b\",\"label\":\"B\"}\n{\"step\":1}\n");
    host.progressInput("{\"step\":\"a\",\"label\":\"A\",\"state\":\"done\",\"seconds\":3}\n");
    try std.testing.expectEqual(2, host.progress.steps.len);
    try std.testing.expect(host.progress.steps[0].state == .done);
    try std.testing.expectEqualStrings("B", host.progress.steps[1].label);
    host.progressInput("50\n");
    host.progressEnd();
    try std.testing.expectEqual(50, host.progress.percent);
}

test "dialog bridge snapshots, copies the first answer and clears password input" {
    var host = testHost(.{ .mode = .password });
    var dialog: @import("md-shared").Dialog(Host) = .{ .model = &host, .sensitive = true };
    const a = std.testing.allocator;
    const snapshot = try dialog.run(a, .spec);
    defer a.free(snapshot.text);
    try std.testing.expect(std.mem.indexOf(u8, snapshot.text, "password") != null);
    var secret = "abc".*;
    _ = try dialog.run(a, .{ .submit = .{ .values = &.{&secret} } });
    _ = try dialog.run(a, .cancel);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0 }, &secret);
    const result = host.outcome.?.ok.?;
    defer a.free(result);
    try std.testing.expectEqualStrings("abc\n", result);
}
