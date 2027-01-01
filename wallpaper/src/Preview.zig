//! `md-wallpaper --preview`: draws a shader off the screen, one picture at a time, so that the window can
//! show it before anything is put on the desktop. It also says at once what is wrong with a shader.
//!
//! The window's library (../window/native.zig) starts it when the window first asks for a picture. It
//! listens on a socket beside the live wallpaper's, and ends after some seconds without a request, which
//! takes the graphics driver's memory with it. Each connection is one picture:
//!
//!   in:  u32 length | JSON of Request | the image as a PPM file, or nothing to keep the last one
//!   out: an Answer as one byte | RGBA pixels from the top left, or what is wrong with the shader
//!
//! The GPU is any of the computer's: it draws only for the window, which the browser shows.

const std = @import("std");
const linux = std.os.linux;
const Picture = @import("Picture.zig");
const Shader = @import("Shader.zig");
const socket = @import("socket.zig");

pub const Request = struct {
    shader: []const u8,
    width: u32,
    height: u32,
    /// Counted from 0 by the window. At 0 a shader that reads `previous` starts from black.
    frame: u31 = 0,
    seconds: f64 = 0,
    /// In pixels of the picture, from its top left.
    pointer: ?[2]f32 = null,
    hole: u16 = 0,
};

pub const Answer = enum(u8) { drawn = 0, wrong = 1 };

/// A picture larger than this is no preview.
const most_pixels = 1920 * 1080;
/// Or an image of 512 MB, as a .wall file may have.
const max_request = 520 << 20;
/// Since the last request. The window asks many times a second while it shows one.
const idle_ms = 15_000;

/// A shader that compiles anywhere, to make the context with: the first one asked for may be wrong.
const blank = "#version 300 es\nprecision mediump float;\nout vec4 color;\nvoid main() { color = vec4(0.0, 0.0, 0.0, 1.0); }";

shader: ?Shader = null,
/// What the shader was made from. Also a wrong one, which needn't be tried again.
source: std.ArrayList(u8) = .empty,
wrong: std.ArrayList(u8) = .empty,
problem: std.ArrayList(u8) = .empty,
/// The last two pictures, for a shader that reads `previous`, at this size.
textures: ?[2]Shader.Texture = null,
width: u32 = 0,
height: u32 = 0,

const Preview = @This();
const gpa = std.heap.page_allocator;

pub fn run(path: []const u8) !u8 {
    const listening = try socket.listen(path);
    // Left behind when it ends: a newer one may have taken its place. The next one replaces it.
    var preview: Preview = .{};
    while (true) {
        var poll = [_]linux.pollfd{.{ .fd = listening, .events = linux.POLL.IN, .revents = 0 }};
        const ready = linux.poll(&poll, 1, idle_ms);
        if (linux.errno(ready) == .INTR) continue;
        if (ready == 0) return 0;
        const from = socket.accept(listening, 2000) catch continue;
        defer _ = linux.close(from);
        var memory: std.heap.ArenaAllocator = .init(gpa);
        defer memory.deinit();
        preview.answer(memory.allocator(), from) catch |err| {
            socket.writeAll(from, &.{@backingInt(Answer.wrong)}) catch continue;
            socket.writeAll(from, @errorName(err)) catch continue;
        };
    }
}

fn answer(p: *Preview, arena: std.mem.Allocator, to: linux.fd_t) !void {
    const all = try socket.readAll(arena, to, max_request);
    if (all.len < 4) return error.NoRequest;
    const length = std.mem.readInt(u32, all[0..4], .little);
    if (all.len < 4 + length) return error.NoRequest;
    const request = try std.json.parseFromSliceLeaky(Request, arena, all[4..][0..length], .{ .ignore_unknown_fields = true });
    const image = all[4 + length ..];
    const width, const height = .{ request.width, request.height };
    if (width == 0 or height == 0 or @as(u64, width) * height > most_pixels) return error.PreviewSize;

    if (p.shader == null) p.shader = try .init(arena, blank, null, try openAnyGpu(), &.{}, true);
    const shader = &p.shader.?;
    if (image.len > 0) try shader.setImage(arena, try .parse(image));
    const changed = !std.mem.eql(u8, request.shader, p.source.items);
    if (changed) {
        if (std.mem.eql(u8, request.shader, p.wrong.items)) return p.reply(to, .wrong, p.problem.items);
        shader.use(arena, try arena.dupeSentinel(u8, request.shader, 0)) catch |err| {
            const text = if (Shader.problem().len > 0) Shader.problem() else @errorName(err);
            try replace(&p.wrong, request.shader);
            try replace(&p.problem, text);
            return p.reply(to, .wrong, text);
        };
        try replace(&p.source, request.shader);
    }

    if (p.textures == null or p.width != width or p.height != height) {
        if (p.textures) |old| for (old) |t| Shader.freePlain(t);
        p.textures = null;
        p.textures = .{ try Shader.plainTexture(width, height), try Shader.plainTexture(width, height) };
        p.width, p.height = .{ width, height };
    }
    const textures = p.textures.?;
    const frame = request.frame;
    // A new shader, or a new size, starts from black as the first picture on the desktop does.
    const fresh = frame == 0 or changed;
    const into = textures[frame % 2];
    shader.draw(into, if (fresh) null else textures[(frame + 1) % 2], .{
        .width = width,
        .height = height,
        .frame = frame,
        .seconds = request.seconds,
        .pointer = request.pointer,
        .hole = request.hole,
    });
    const rgba = try arena.alloc(u8, @as(usize, width) * height * 4);
    Shader.readRgba(into, rgba, width, height);
    try p.reply(to, .drawn, rgba);
}

fn reply(_: *Preview, to: linux.fd_t, what: Answer, bytes: []const u8) !void {
    try socket.writeAll(to, &.{@backingInt(what)});
    try socket.writeAll(to, bytes);
}

fn replace(list: *std.ArrayList(u8), with: []const u8) !void {
    list.clearRetainingCapacity();
    try list.appendSlice(gpa, with);
}

/// The first GPU that can draw. Its render node needs no permission that a user session doesn't have.
fn openAnyGpu() !linux.fd_t {
    for (128..192) |n| {
        var buffer: [32]u8 = undefined;
        const path = std.fmt.bufPrintSentinel(&buffer, "/dev/dri/renderD{d}", .{n}, 0) catch unreachable;
        const fd = linux.open(path, .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0);
        if (linux.errno(fd) == .SUCCESS) return @intCast(fd);
    }
    return error.NoGpu;
}
