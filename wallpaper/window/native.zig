//! Lets the window start md-wallpaper, which a page can't do itself, and get pictures of a shader
//! from `md-wallpaper --preview` (../src/Preview.zig).

const std = @import("std");
const linux = std.os.linux;
const aerogel = @import("aerogel");
const socket = @import("socket");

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

fn newIo(threaded: *std.Io.Threaded) std.Io {
    threaded.* = .init_single_threaded;
    threaded.allocator = std.heap.c_allocator;
    threaded.environ = .{ .process_environ = .{ .block = .{ .slice = std.mem.span(std.c.environ) } } };
    threaded.environ_initialized = false;
    return threaded.io();
}

/// Beside aerogel, where both are installed. In a checkout it is found in $PATH.
fn program(io: std.Io, path: *[std.fs.max_path_bytes:0]u8) ![:0]const u8 {
    var folder: [std.fs.max_path_bytes]u8 = undefined;
    const len = try std.process.executableDirPath(io, &folder);
    const beside = try std.fmt.bufPrintSentinel(path, "{s}/md-wallpaper", .{folder[0..len]}, 0);
    return if (std.Io.Dir.cwd().access(io, beside, .{})) beside else |_| "md-wallpaper";
}

/// Returns once the wallpaper shows, or can't.
fn wallpaper(arena: *aerogel.Arena, request: *const Request, raw: []const u8) !Reply {
    const gpa = std.heap.c_allocator;
    var threaded: std.Io.Threaded = undefined;
    const io = newIo(&threaded);
    var path: [std.fs.max_path_bytes:0]u8 = undefined;
    const program_path = try program(io, &path);

    const Action = enum { live, still, edit, stop, status };
    const action = std.meta.stringToEnum(Action, request.action.slice(raw)) orelse return error.UnknownAction;
    const input = request.input.slice(raw);
    // Not something it would take for an option.
    if (action != .edit and input.len > 0 and !std.fs.path.isAbsolute(input)) return error.NotAbsolute;
    var args: [4][]const u8 = undefined;
    var list: std.ArrayList([]const u8) = .initBuffer(&args);
    list.appendSliceAssumeCapacity(switch (action) {
        .live => &.{ program_path, "--wait", "--live" },
        .still => &.{ program_path, "--wait" },
        .edit => &.{ program_path, "--edit" },
        .stop => &.{ program_path, "--stop" },
        .status => &.{ program_path, "--status" },
    });
    if (input.len > 0) list.appendAssumeCapacity(input);

    const result = try std.process.run(gpa, io, .{ .argv = list.items, .stdout_limit = .limited(64 << 10), .stderr_limit = .limited(64 << 10) });
    defer gpa.free(result.stdout);
    defer gpa.free(result.stderr);
    const code: i32 = if (result.term == .exited) result.term.exited else -1;
    return .{ .code = code, .text = try arena.string(std.mem.trim(u8, if (code == 0) result.stdout else result.stderr, " \n")) };
}

const PreviewRequest = extern struct {
    /// The JSON of Request in ../src/Preview.zig.
    json: aerogel.String,
    /// A PPM file, when the image has changed. Empty otherwise.
    image: aerogel.Bytes,
};
const PreviewReply = extern struct {
    /// RGBA, from the top left. Empty if the shader is wrong.
    pixels: aerogel.Bytes,
    /// What is wrong with the shader.
    problem: aerogel.String,
};

/// One picture. Starts `md-wallpaper --preview` the first time, and again after it has ended for want of requests.
fn preview(arena: *aerogel.Arena, request: *const PreviewRequest, raw: []const u8) !PreviewReply {
    const gpa = std.heap.c_allocator;
    const runtime = std.c.getenv("XDG_RUNTIME_DIR") orelse return error.NoRuntimeDir;
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const path = try std.fmt.bufPrint(&buffer, "{s}/md-wallpaper-preview.sock", .{std.mem.span(runtime)});
    const to = socket.connect(path) catch try startPreview(path);
    defer _ = linux.close(to);

    const json = request.json.slice(raw);
    var length: [4]u8 = undefined;
    std.mem.writeInt(u32, &length, @intCast(json.len), .little);
    try socket.writeAll(to, &length);
    try socket.writeAll(to, json);
    try socket.writeAll(to, request.image.slice(raw));
    _ = linux.shutdown(to, linux.SHUT.WR);
    var memory: std.heap.ArenaAllocator = .init(gpa);
    defer memory.deinit();
    const answer = try socket.readAll(memory.allocator(), to, 64 << 20);
    if (answer.len == 0) return error.PreviewStopped;
    return if (answer[0] == 0)
        .{ .pixels = try arena.bytes(answer[1..]), .problem = .{} }
    else
        .{ .pixels = .{}, .problem = try arena.string(answer[1..]) };
}

/// Looks in $PATH, for a checkout.
extern "c" fn execvp(file: [*:0]const u8, argv: [*:null]const ?[*:0]const u8) c_int;

/// Detached, so that aerogel needn't wait for it to end.
fn startPreview(path: []const u8) !linux.fd_t {
    var threaded: std.Io.Threaded = undefined;
    const io = newIo(&threaded);
    var program_buffer: [std.fs.max_path_bytes:0]u8 = undefined;
    const program_path = try program(io, &program_buffer);
    const child = linux.fork();
    if (linux.errno(child) != .SUCCESS) return error.NoFork;
    if (child == 0) {
        _ = linux.setsid();
        // The grandchild belongs to init, which reaps it.
        if (linux.fork() != 0) linux.exit_group(0);
        const argv = [_:null]?[*:0]const u8{ program_path, "--preview" };
        _ = execvp(program_path, &argv);
        linux.exit_group(127);
    }
    var status: i32 = undefined;
    while (linux.errno(linux.waitpid(@intCast(child), &status, 0)) == .INTR) {}
    // It listens before it loads the graphics driver.
    for (0..150) |_| {
        if (socket.connect(path)) |to| return to else |_| {}
        io.sleep(.fromMilliseconds(20), .awake) catch {};
    }
    return error.PreviewDoesNotStart;
}

comptime {
    _ = aerogel.exportLibrary(.{ .functions = .{ .wallpaper = wallpaper, .preview = preview } });
}
