//! Linux desktop operations usable by CLI programs without a bridge.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Tool = enum { md_dialog, zenity, kdialog };
pub const default_tools = [_]Tool{ .zenity, .kdialog };
pub const Result = struct { code: u8, out: []u8 };

/// Run a Zenity-compatible dialog. The caller owns stdout and must wipe secrets.
pub fn runDialog(a: Allocator, io: std.Io, programs: []const []const u8, args: []const []const u8) !Result {
    const argv = try std.mem.concat(a, []const u8, &.{ &.{""}, args });
    defer a.free(argv);
    for (programs) |name| {
        argv[0] = name;
        const result = std.process.run(a, io, .{
            .argv = argv,
            .stdout_limit = .limited(8192),
            .stderr_limit = .limited(64 * 1024),
            .reserve_amount = 8192,
        }) catch |err| switch (err) {
            error.FileNotFound => continue,
            else => return err,
        };
        a.free(result.stderr);
        return .{ .code = if (result.term == .exited) result.term.exited else 255, .out = result.stdout };
    }
    return error.FileNotFound;
}

/// Owned absolute path, null on cancellation. Only fall back on missing programs.
pub fn pickFolder(a: Allocator, io: std.Io, title: []const u8, tools: []const Tool, home: []const u8) !?[]u8 {
    for (tools) |tool| {
        const name = switch (tool) {
            .md_dialog => "md-dialog",
            .zenity => "zenity",
            .kdialog => "kdialog",
        };
        const args: []const []const u8 = if (tool == .kdialog)
            &.{ "--getexistingdirectory", home, "--title", title }
        else
            &.{ "--file-selection", "--title", title, "--directory" };
        const result = runDialog(a, io, &.{name}, args) catch |err| switch (err) {
            error.FileNotFound => continue,
            else => return err,
        };
        defer a.free(result.out);
        if (result.code == 1) return null;
        if (result.code != 0) return error.PickerFailed;
        const path = std.mem.trimEnd(u8, result.out, "\r\n");
        if (!std.fs.path.isAbsolute(path) or std.mem.indexOfScalar(u8, path, 0) != null) return error.InvalidPath;
        return try a.dupe(u8, path);
    }
    return error.PickerUnavailable;
}

/// Open an authorized absolute path. The host supplies its detached spawn function.
pub fn open(path: []const u8, preferred: ?[]const u8, ctx: anytype, comptime spawn: anytype) !void {
    if (!std.fs.path.isAbsolute(path) or std.mem.indexOfScalar(u8, path, 0) != null) return error.InvalidPath;
    if (preferred) |program| {
        if (spawn(ctx, &.{ program, path })) |_| return else |_| {}
    }
    try spawn(ctx, &.{ "xdg-open", path });
}

/// Keep the returned file open while running. On contention, return null and optionally request exit.
pub fn singleInstance(arena: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, id: []const u8, behavior: enum { refuse, toggle }) !?std.Io.File {
    if (id.len == 0 or std.mem.indexOfAny(u8, id, "/\x00") != null) return error.InvalidAppId;
    const basename = try std.fmt.allocPrint(arena, "{s}.pid", .{id});
    defer arena.free(basename);
    const path = try std.fs.path.join(arena, &.{ env.get("XDG_RUNTIME_DIR") orelse return error.NoRuntimeDir, basename });
    defer arena.free(path);
    const file = try std.Io.Dir.cwd().createFile(io, path, .{ .read = true, .truncate = false, .permissions = .fromMode(0o600) });
    errdefer file.close(io);
    var buf: [16]u8 = undefined;
    if (!try file.tryLock(io, .exclusive)) {
        if (behavior == .refuse) {
            file.close(io);
            return null;
        }
        // Whoever holds the lock is alive, so the number is its own. Empty: it has only just started.
        const text = buf[0..try file.readPositionalAll(io, &buf, 0)];
        file.close(io);
        const pid = std.fmt.parseInt(std.posix.pid_t, text, 10) catch return null;
        if (pid > 1) std.posix.kill(pid, .TERM) catch {};
        return null;
    }
    try file.setLength(io, 0);
    try file.writePositionalAll(io, try std.fmt.bufPrint(&buf, "{d}", .{std.c.getpid()}), 0);
    return file;
}

test "desktop opener passes one literal filename and falls back on missing preferred command" {
    const Fake = struct {
        fn spawn(count: *usize, argv: []const []const u8) !void {
            count.* += 1;
            try std.testing.expectEqual(2, argv.len);
            try std.testing.expectEqualStrings("/tmp/one ; two", argv[1]);
            if (count.* == 1) return error.FileNotFound;
            try std.testing.expectEqualStrings("xdg-open", argv[0]);
        }
    };
    var count: usize = 0;
    try open("/tmp/one ; two", "thunar", &count, Fake.spawn);
    try std.testing.expectEqual(2, count);
    try std.testing.expectError(error.InvalidPath, open("relative", null, &count, Fake.spawn));
}
