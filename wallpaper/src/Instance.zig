//! The one md-wallpaper that runs on this compositor, and the files it keeps in aerogel's data folder:
//!   current.wall        what was started last, for `md-wallpaper` without a file
//!   still-1920x1080     the last still picture of a shader, so that it isn't drawn again at login
//!
//! A new one first shows its picture over the old one and only then ends it. So nothing blinks, and
//! a wallpaper that can't be drawn leaves the old one alone.

const std = @import("std");
const linux = std.os.linux;
const Io = std.Io;
const Instance = @This();

io: Io,
/// This program's file, for starting it again.
program: [:0]const u8,
environment: [*:null]const ?[*:0]const u8,
folder: []const u8,
current: [:0]const u8,
/// Has the process ID of the running one, and `live` if it is.
running: []const u8,
/// Where a live one takes edits. See Edit.zig.
socket: []const u8,
/// Where the window's preview draws. See Preview.zig.
preview: []const u8,

pub const Other = struct { pid: linux.pid_t, live: bool };

pub fn init(arena: std.mem.Allocator, io: Io, environ: std.process.Environ, runtime_dir: []const u8, display: []const u8) !Instance {
    // Also when started by another name. The kernel cuts it off at 15 characters.
    _ = linux.prctl(@backingInt(linux.PR.SET_NAME), @intFromPtr(name.ptr), 0, 0, 0);
    var path: [std.fs.max_path_bytes]u8 = undefined;
    const len = linux.readlink("/proc/self/exe", &path, path.len);
    if (linux.errno(len) != .SUCCESS) return error.NoProc;

    const data = environ.getPosix("XDG_DATA_HOME") orelse "";
    const home = environ.getPosix("HOME") orelse return error.NoHome;
    const base = if (data.len > 0) data else try std.fs.path.join(arena, &.{ home, ".local/share" });
    const folder = try std.fs.path.join(arena, &.{ base, "aerogel", name });
    return .{
        .io = io,
        .program = try arena.dupeSentinel(u8, path[0..len], 0),
        .environment = @ptrCast(environ.block.slice.ptr),
        .folder = folder,
        .current = try std.fmt.allocPrintSentinel(arena, "{s}/current.wall", .{folder}, 0),
        .running = try std.fmt.allocPrint(arena, "{s}/{s}-{s}", .{ runtime_dir, name, std.fs.path.basename(display) }),
        .socket = try std.fmt.allocPrint(arena, "{s}/{s}-{s}.sock", .{ runtime_dir, name, std.fs.path.basename(display) }),
        .preview = try std.fmt.allocPrint(arena, "{s}/{s}-preview.sock", .{ runtime_dir, name }),
    };
}

const name: [:0]const u8 = "md-wallpaper";

pub fn other(instance: Instance) ?Other {
    var buffer: [64]u8 = undefined;
    const text = Io.Dir.cwd().readFile(instance.io, instance.running, &buffer) catch return null;
    var words = std.mem.tokenizeAny(u8, text, " \n");
    const pid = std.fmt.parseInt(linux.pid_t, words.next() orelse return null, 10) catch return null;
    if (pid <= 0 or pid == linux.getpid()) return null;
    // After a crash the number may be some other program's.
    var path: [32]u8 = undefined;
    var found: [32]u8 = undefined;
    const comm = Io.Dir.cwd().readFile(instance.io, std.fmt.bufPrint(&path, "/proc/{d}/comm", .{pid}) catch unreachable, &found) catch return null;
    if (!std.mem.eql(u8, std.mem.trimEnd(u8, comm, "\n"), name)) return null;
    return .{ .pid = pid, .live = std.mem.eql(u8, words.next() orelse "", "live") };
}

/// Ends the old one, now that this one shows.
pub fn takeOver(instance: Instance, live: bool) !void {
    if (instance.other()) |old| _ = linux.kill(old.pid, .TERM);
    var buffer: [32]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, "{d}{s}\n", .{ linux.getpid(), if (live) " live" else "" }) catch unreachable;
    try Io.Dir.cwd().writeFile(instance.io, .{ .sub_path = instance.running, .data = text });
}

/// Starts this program again beside this one. Returns its process.
pub fn start(instance: Instance, args: [*:null]const ?[*:0]const u8) linux.pid_t {
    const child = linux.fork();
    if (linux.errno(child) != .SUCCESS) return 0;
    if (child != 0) return @intCast(child);
    _ = linux.execve(instance.program, args, instance.environment);
    linux.exit_group(1);
}

fn stillPath(instance: Instance, buffer: []u8, width: u32, height: u32) ![]const u8 {
    return std.fmt.bufPrint(buffer, "{s}/still-{d}x{d}", .{ instance.folder, width, height });
}

/// Fills `pixels` with the saved picture of the wallpaper with this hash. False if there is none.
pub fn readStill(instance: Instance, hash: u64, pixels: []u32, stride: u32, width: u32, height: u32) bool {
    var path: [std.fs.max_path_bytes]u8 = undefined;
    const file = Io.Dir.cwd().openFile(instance.io, instance.stillPath(&path, width, height) catch return false, .{}) catch return false;
    defer file.close(instance.io);
    var reader = file.reader(instance.io, &.{});
    var saved: u64 = 0;
    reader.interface.readSliceAll(std.mem.asBytes(&saved)) catch return false;
    if (saved != hash) return false;
    for (0..height) |y| reader.interface.readSliceAll(std.mem.sliceAsBytes(pixels[y * stride ..][0..width])) catch return false;
    return true;
}

pub fn writeStill(instance: Instance, hash: u64, pixels: []const u32, stride: u32, width: u32, height: u32) !void {
    const cwd = Io.Dir.cwd();
    try cwd.createDirPath(instance.io, instance.folder);
    var path_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const path = try instance.stillPath(&path_buffer, width, height);
    var new_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const new = try std.fmt.bufPrint(&new_buffer, "{s}.new", .{path});
    {
        const file = try cwd.createFile(instance.io, new, .{});
        defer file.close(instance.io);
        var writer = file.writer(instance.io, &.{});
        try writer.interface.writeAll(std.mem.asBytes(&hash));
        for (0..height) |y| try writer.interface.writeAll(std.mem.sliceAsBytes(pixels[y * stride ..][0..width]));
        try writer.interface.flush();
    }
    try cwd.rename(new, cwd, path, instance.io);
}
