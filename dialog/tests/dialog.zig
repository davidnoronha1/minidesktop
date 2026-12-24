const std = @import("std");
const dialog_mod = @import("../src/dialog.zig");
const Host = dialog_mod.Host;
const Outcome = dialog_mod.Outcome;
const spec = @import("../src/spec.zig");

fn testHost(dialog_spec: spec.DialogSpec) Host {
    return Host.init(std.testing.allocator, std.testing.io, dialog_spec);
}

/// The queued outcome, without blocking.
fn taken(host: *Host) !?Outcome {
    var one: [1]Outcome = undefined;
    return if (try host.outcomes.get(host.io, &one, 0) == 1) one[0] else null;
}

test "progress: --auto-close ends at 100, ignoring the rest" {
    var host = testHost(.{ .mode = .progress, .auto_close = true });
    host.outcomes = .init(&host.outcome_buf);
    defer host.progress_text.deinit(host.allocator);

    var reader = std.Io.Reader.fixed("# Hello\n25\n100\n# Ignored\n");
    host.readProgress(&reader);
    try std.testing.expectEqualStrings("Hello", host.progress.text.?);
    try std.testing.expectEqual(100, host.progress.percent);
    try std.testing.expect((try taken(&host)).? == .ok);
    try std.testing.expect(try taken(&host) == null);
}

test "progress: end of input waits for OK" {
    var host = testHost(.{ .mode = .progress });
    host.outcomes = .init(&host.outcome_buf);
    defer host.progress_text.deinit(host.allocator);

    var reader = std.Io.Reader.fixed("# Working\n40"); // no trailing newline
    host.readProgress(&reader);
    try std.testing.expectEqualStrings("Working", host.progress.text.?);
    try std.testing.expect(host.progress.done);
    try std.testing.expect(try taken(&host) == null);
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
