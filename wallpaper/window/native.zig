//! Lets the window start md-wallpaper, which a page can't do itself.

const std = @import("std");
const aerogel = @import("aerogel");

/// Otherwise every thread of aerogel gets a 256 KB copy.
pub const std_options: std.Options = .{ .signal_stack_size = null };

const Request = extern struct {
    /// `live` or `still` to show a wallpaper, `edit`, `stop` or `status`.
    action: aerogel.String,
    /// The .wall file to show. Empty for the one shown last. For `edit`, the JSON of ../src/Edit.zig.
    input: aerogel.String,
};
const Reply = extern struct {
    /// What it exited with. -1 if it crashed.
    code: i32,
    /// What it printed: the status, or what is wrong with a shader.
    text: aerogel.String,
};

/// Returns once the wallpaper shows, or can't.
fn wallpaper(arena: *aerogel.Arena, request: *const Request, raw: []const u8) !Reply {
    const gpa = std.heap.c_allocator;
    var threaded: std.Io.Threaded = .init_single_threaded;
    threaded.allocator = gpa;
    threaded.environ = .{ .process_environ = .{ .block = .{ .slice = std.mem.span(std.c.environ) } } };
    threaded.environ_initialized = false;
    const io = threaded.io();

    // Beside aerogel, where both are installed. In a checkout it is found in $PATH.
    var folder: [std.fs.max_path_bytes]u8 = undefined;
    const len = try std.process.executableDirPath(io, &folder);
    var path: [std.fs.max_path_bytes]u8 = undefined;
    const beside = try std.fmt.bufPrint(&path, "{s}/md-wallpaper", .{folder[0..len]});
    const program = if (std.Io.Dir.cwd().access(io, beside, .{})) beside else |_| "md-wallpaper";

    const Action = enum { live, still, edit, stop, status };
    const action = std.meta.stringToEnum(Action, request.action.slice(raw)) orelse return error.UnknownAction;
    const input = request.input.slice(raw);
    // Not something it would take for an option.
    if (action != .edit and input.len > 0 and !std.fs.path.isAbsolute(input)) return error.NotAbsolute;
    var args: [4][]const u8 = undefined;
    var list: std.ArrayList([]const u8) = .initBuffer(&args);
    list.appendSliceAssumeCapacity(switch (action) {
        .live => &.{ program, "--wait", "--live" },
        .still => &.{ program, "--wait" },
        .edit => &.{ program, "--edit" },
        .stop => &.{ program, "--stop" },
        .status => &.{ program, "--status" },
    });
    if (input.len > 0) list.appendAssumeCapacity(input);

    const result = try std.process.run(gpa, io, .{ .argv = list.items, .stdout_limit = .limited(64 << 10), .stderr_limit = .limited(64 << 10) });
    defer gpa.free(result.stdout);
    defer gpa.free(result.stderr);
    const code: i32 = if (result.term == .exited) result.term.exited else -1;
    return .{ .code = code, .text = try arena.string(std.mem.trim(u8, if (code == 0) result.stdout else result.stderr, " \n")) };
}

comptime {
    _ = aerogel.exportLibrary(.{ .functions = .{ .wallpaper = wallpaper } });
}
