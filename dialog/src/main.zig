const std = @import("std");
const spec = @import("spec.zig");
const dialog = @import("dialog.zig");

pub fn main(init: std.process.Init) u8 {
    return run(init) catch |err| {
        std.debug.print("md-dialog: {s}\n", .{describe(err)});
        return @backingInt(spec.ExitCode.err);
    };
}

fn describe(err: anyerror) []const u8 {
    return switch (err) {
        error.DaemonBinaryNotFound => "aerogel daemon binary not found (set AEROGEL_DAEMON or add aerogel-prod to PATH)",
        error.DaemonStartTimeout => "timed out waiting for the aerogel daemon to start (check AEROGEL_DAEMON)",
        error.DaemonWindowFailed => "the aerogel daemon could not open the dialog window",
        else => @errorName(err),
    };
}

fn run(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const rest = try arena.alloc([]const u8, args.len -| 1);
    for (rest, 0..) |*arg, i| arg.* = args[i + 1];

    switch (try spec.parseArgs(arena, rest)) {
        .help => {
            try std.Io.File.stdout().writeStreamingAll(init.io, spec.usage_text);
            return @backingInt(spec.ExitCode.ok);
        },
        .err => |message| {
            std.debug.print("md-dialog: {s}\n", .{message});
            return @backingInt(spec.ExitCode.err);
        },
        // Does not return: see dialog.zig.
        .spec => |dialog_spec| try dialog.run(init, dialog_spec),
    }
}
