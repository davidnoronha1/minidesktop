//! Draws with a GLSL ES fragment shader, into memory the compositor's GPU reads directly. Loads
//! the graphics driver's libraries, tens of MB, so only for a wallpaper that moves: a still one is
//! drawn by a child process, which takes them with it when it ends.
//!
//! A shader gets whichever of these it declares:
//!   uniform float time;             seconds since the start
//!   uniform int frame;              pictures drawn before this one
//!   uniform vec2 resolution;        of the screen, in pixels
//!   uniform vec2 pointer;           where the mouse is, in pixels, or negative while it is elsewhere
//!   uniform float hole;             the radius of the hole to make around it, in pixels, from --hole
//!   uniform sampler2D previous;     the last picture, black in frame 0. Repeats past its edges.
//!   uniform sampler2D image;        the wallpaper's image, if it has one

const std = @import("std");
const linux = std.os.linux;
const c = @import("gpu");
const Picture = @import("Picture.zig");
const Options = @import("Options.zig");
const Shader = @This();

/// The functions used of the libraries, looked up by these names when they are loaded.
const Api = api: {
    @setEvalBranchQuota(20_000);
    const names = [_][]const u8{
        "gbm_create_device",
        "eglGetPlatformDisplay",
        "eglInitialize",
        "eglBindAPI",
        "eglCreateContext",
        "eglMakeCurrent",
        "glCreateProgram",
        "glLinkProgram",
        "glGetProgramiv",
        "glUseProgram",
        "glReleaseShaderCompiler",
        "eglGetProcAddress",
        "glGetUniformLocation",
        "glCreateShader",
        "glDeleteShader",
        "glDeleteProgram",
        "glShaderSource",
        "glCompileShader",
        "glAttachShader",
        "glGetShaderiv",
        "glGetShaderInfoLog",
        "glDeleteFramebuffers",
        "glDeleteTextures",
        "gbm_bo_destroy",
        "gbm_bo_create_with_modifiers2",
        "gbm_bo_get_modifier",
        "gbm_bo_create",
        "gbm_bo_get_plane_count",
        "gbm_bo_get_fd_for_plane",
        "gbm_bo_get_offset",
        "gbm_bo_get_stride_for_plane",
        "eglCreateImage",
        "eglDestroyImage",
        "glGenTextures",
        "glBindTexture",
        "glTexParameteri",
        "glGenFramebuffers",
        "glBindFramebuffer",
        "glFramebufferTexture2D",
        "glCheckFramebufferStatus",
        "glViewport",
        "glUniform1f",
        "glUniform1i",
        "glUniform2f",
        "glDrawArrays",
        "eglCreateSync",
        "eglClientWaitSync",
        "glFinish",
        "eglDestroySync",
        "glReadPixels",
        "glPixelStorei",
        "glTexImage2D",
        "glActiveTexture",
        "glGenerateMipmap",
    };
    var types: [names.len]type = undefined;
    // From the headers' types, as naming a function itself would link its library.
    for (&types, names) |*T, name| {
        var upper: [name.len]u8 = undefined;
        T.* = @typeInfo(@field(c, "PFN" ++ std.ascii.upperString(&upper, name) ++ "PROC")).optional.child;
    }
    break :api @Struct(.auto, null, &names, &types, &@splat(.{}));
};

fn load() !Api {
    var libraries: [3]std.DynLib = undefined;
    for (&libraries, [_][:0]const u8{ "libEGL.so.1", "libGLESv2.so.2", "libgbm.so.1" }) |*library, name| {
        library.* = std.DynLib.openZ(name) catch {
            std.log.err("life and --shader need {s}", .{name});
            return error.NoGraphicsLibrary;
        };
    }
    var loaded: Api = undefined;
    inline for (@typeInfo(Api).@"struct".field_names) |name| {
        @field(loaded, name) = for (&libraries) |*library| {
            if (library.lookup(@FieldType(Api, name), name)) |function| break function;
        } else return error.OldGraphicsLibrary;
    }
    return loaded;
}
var api: Api = undefined;

/// What the driver says of a shader that doesn't compile.
var log: [4096:0]u8 = @splat(0);

pub fn problem() []const u8 {
    return std.mem.trim(u8, std.mem.sliceTo(&log, 0), " \n");
}

gbm: *c.gbm_device,
egl: c.EGLDisplay,
program: c.GLuint = 0,
/// The memory layouts the driver may choose from.
modifiers: []const u64,
/// Whether the driver may also use one that it doesn't name.
implicit: bool,
/// An extension, which the libraries don't export.
imageToTexture: *const fn (c.GLenum, c.EGLImage) callconv(.c) void,
time: c.GLint,
frame: c.GLint,
resolution: c.GLint,
pointer: c.GLint,
hole: c.GLint,
/// Reads back the last picture, or counts them.
previous: bool,
/// The texture of the wallpaper's image, or 0.
image: c.GLuint = 0,
moves: bool,

pub const format = c.GBM_FORMAT_XRGB8888;
/// In place of a modifier: a layout only the driver knows, which it recognises in the compositor.
pub const implicit_modifier: u64 = (1 << 56) - 1;

/// One triangle that covers the screen.
const vertex = "void main() { gl_Position = vec4(vec2(gl_VertexID & 1, gl_VertexID >> 1) * 4.0 - 1.0, 0, 1); }";

/// `device` is the compositor's GPU, and `modifiers` and `implicit` the memory layouts it can show.
pub fn init(arena: std.mem.Allocator, source: [:0]const u8, image: ?Picture, device: linux.fd_t, modifiers: []const u64, implicit: bool) !Shader {
    api = try load();
    const gbm = api.gbm_create_device(device) orelse return error.NoGbm;
    const egl = api.eglGetPlatformDisplay(c.EGL_PLATFORM_GBM_KHR, gbm, null);
    if (api.eglInitialize(egl, null, null) == 0) return error.NoEgl;
    _ = api.eglBindAPI(c.EGL_OPENGL_ES_API);
    const context = api.eglCreateContext(egl, null, null, &[_]c.EGLint{ c.EGL_CONTEXT_MAJOR_VERSION, 3, c.EGL_NONE });
    if (api.eglMakeCurrent(egl, null, null, context) == 0) return error.NoOpenGlEs3;

    var s: Shader = .{
        .gbm = gbm,
        .egl = egl,
        .modifiers = modifiers,
        .implicit = implicit,
        .imageToTexture = @ptrCast(api.eglGetProcAddress("glEGLImageTargetTexture2DOES") orelse return error.NoDmabufs),
        .time = undefined,
        .frame = undefined,
        .resolution = undefined,
        .pointer = undefined,
        .hole = undefined,
        .previous = undefined,
        .moves = undefined,
    };
    s.use(arena, source) catch |err| {
        if (problem().len > 0) std.log.err("{s}", .{problem()});
        return err;
    };
    // Also if this one doesn't look at it: the next one may.
    if (image) |picture| try s.setImage(arena, picture);
    return s;
}

/// The wallpaper's image, in place of the one before.
pub fn setImage(s: *Shader, arena: std.mem.Allocator, picture: Picture) !void {
    // Beside `previous`, which is texture 0.
    api.glActiveTexture(c.GL_TEXTURE1);
    defer api.glActiveTexture(c.GL_TEXTURE0);
    if (s.image != 0) api.glDeleteTextures(1, &s.image);
    s.image = 0;
    s.image = try upload(arena, picture);
}

/// Draws with this shader from now on. If it is wrong, goes on with the last.
pub fn use(s: *Shader, arena: std.mem.Allocator, source: [:0]const u8) !void {
    log[0] = 0;
    // Both have to have the same #version.
    const version = source[0 .. std.mem.findScalar(u8, source, '\n') orelse source.len];
    const program = api.glCreateProgram();
    errdefer api.glDeleteProgram(program);
    try compile(program, c.GL_VERTEX_SHADER, try std.fmt.allocPrintSentinel(arena, "{s}\n{s}", .{ version, vertex }, 0));
    try compile(program, c.GL_FRAGMENT_SHADER, source);
    api.glLinkProgram(program);
    var linked: c.GLint = 0;
    api.glGetProgramiv(program, c.GL_LINK_STATUS, &linked);
    if (linked == 0) return error.ShaderDoesNotLink;
    api.glUseProgram(program);
    api.glReleaseShaderCompiler();
    if (s.program != 0) api.glDeleteProgram(s.program);

    s.program = program;
    s.time = api.glGetUniformLocation(program, "time");
    s.frame = api.glGetUniformLocation(program, "frame");
    s.resolution = api.glGetUniformLocation(program, "resolution");
    s.pointer = api.glGetUniformLocation(program, "pointer");
    s.hole = api.glGetUniformLocation(program, "hole");
    s.previous = s.frame >= 0 or api.glGetUniformLocation(program, "previous") >= 0;
    s.moves = s.time >= 0 or s.previous;
    api.glUniform1i(api.glGetUniformLocation(program, "image"), 1);
}

fn compile(program: c.GLuint, kind: c.GLenum, source: [*c]const u8) !void {
    const shader = api.glCreateShader(kind);
    api.glShaderSource(shader, 1, &source, null);
    api.glCompileShader(shader);
    api.glAttachShader(program, shader);
    // Goes with the program.
    api.glDeleteShader(shader);
    var compiled: c.GLint = 0;
    api.glGetShaderiv(shader, c.GL_COMPILE_STATUS, &compiled);
    if (compiled != 0) return;
    api.glGetShaderInfoLog(shader, log.len, null, &log);
    return error.ShaderDoesNotCompile;
}

fn upload(arena: std.mem.Allocator, picture: Picture) !c.GLuint {
    // OpenGL's first row is the lowest.
    const row = @as(usize, picture.width) * 3;
    const flipped = try arena.alloc(u8, picture.rgb.len);
    for (0..picture.height) |y| @memcpy(flipped[(picture.height - 1 - y) * row ..][0..row], picture.rgb[y * row ..][0..row]);
    var texture: c.GLuint = 0;
    api.glGenTextures(1, &texture);
    api.glBindTexture(c.GL_TEXTURE_2D, texture);
    api.glPixelStorei(c.GL_UNPACK_ALIGNMENT, 1);
    api.glTexImage2D(c.GL_TEXTURE_2D, 0, c.GL_RGB8, @intCast(picture.width), @intCast(picture.height), 0, c.GL_RGB, c.GL_UNSIGNED_BYTE, flipped.ptr);
    api.glTexParameteri(c.GL_TEXTURE_2D, c.GL_TEXTURE_WRAP_S, c.GL_CLAMP_TO_EDGE);
    api.glTexParameteri(c.GL_TEXTURE_2D, c.GL_TEXTURE_WRAP_T, c.GL_CLAMP_TO_EDGE);
    api.glTexParameteri(c.GL_TEXTURE_2D, c.GL_TEXTURE_MIN_FILTER, c.GL_LINEAR_MIPMAP_LINEAR);
    // So that an image larger than the screen doesn't flicker.
    api.glGenerateMipmap(c.GL_TEXTURE_2D);
    return texture;
}

/// The memory of one picture.
pub const Texture = struct {
    bo: *c.gbm_bo,
    modifier: u64,
    /// The parts it is in: compressed layouts have the pixels in one, and what is compressed in others.
    planes: usize,
    fds: [4]linux.fd_t = @splat(-1),
    offsets: [4]u32 = @splat(0),
    strides: [4]u32 = @splat(0),
    texture: c.GLuint = 0,
    framebuffer: c.GLuint = 0,

    pub fn deinit(t: Texture) void {
        api.glDeleteFramebuffers(1, &t.framebuffer);
        api.glDeleteTextures(1, &t.texture);
        for (t.fds[0..t.planes]) |fd| _ = linux.close(fd);
        api.gbm_bo_destroy(t.bo);
    }
};

pub fn newTexture(s: Shader, width: u32, height: u32) !Texture {
    var modifier: u64 = undefined;
    const bo = if (api.gbm_bo_create_with_modifiers2(s.gbm, width, height, format, s.modifiers.ptr, @intCast(s.modifiers.len), c.GBM_BO_USE_RENDERING)) |bo| bo: {
        modifier = api.gbm_bo_get_modifier(bo);
        break :bo bo;
    } else bo: {
        // Older drivers have no modifiers.
        modifier = implicit_modifier;
        if (!s.implicit) return error.NoCommonMemoryLayout;
        break :bo api.gbm_bo_create(s.gbm, width, height, format, c.GBM_BO_USE_RENDERING) orelse return error.OutOfGpuMemory;
    };
    var t: Texture = .{ .bo = bo, .modifier = modifier, .planes = @intCast(api.gbm_bo_get_plane_count(bo)) };
    errdefer t.deinit();

    var attributes: [6 + 4 * 10 + 1]c.EGLAttrib = undefined;
    var list: std.ArrayList(c.EGLAttrib) = .initBuffer(&attributes);
    list.appendSliceAssumeCapacity(&.{ c.EGL_WIDTH, width, c.EGL_HEIGHT, height, c.EGL_LINUX_DRM_FOURCC_EXT, format });
    // The offset and the pitch are numbered after the descriptor, and the modifier's high half after the low.
    const fd_names = [4]c.EGLAttrib{ c.EGL_DMA_BUF_PLANE0_FD_EXT, c.EGL_DMA_BUF_PLANE1_FD_EXT, c.EGL_DMA_BUF_PLANE2_FD_EXT, c.EGL_DMA_BUF_PLANE3_FD_EXT };
    const modifier_names = [4]c.EGLAttrib{ c.EGL_DMA_BUF_PLANE0_MODIFIER_LO_EXT, c.EGL_DMA_BUF_PLANE1_MODIFIER_LO_EXT, c.EGL_DMA_BUF_PLANE2_MODIFIER_LO_EXT, c.EGL_DMA_BUF_PLANE3_MODIFIER_LO_EXT };
    for (fd_names[0..t.planes], modifier_names[0..t.planes], 0..) |fd, low, i| {
        const plane: c_int = @intCast(i);
        t.fds[i] = api.gbm_bo_get_fd_for_plane(bo, plane);
        t.offsets[i] = api.gbm_bo_get_offset(bo, plane);
        t.strides[i] = api.gbm_bo_get_stride_for_plane(bo, plane);
        list.appendSliceAssumeCapacity(&.{ fd, t.fds[i], fd + 1, t.offsets[i], fd + 2, t.strides[i] });
        if (modifier != implicit_modifier) list.appendSliceAssumeCapacity(&.{ low, @as(u32, @truncate(modifier)), low + 1, @as(u32, @truncate(modifier >> 32)) });
    }
    list.appendAssumeCapacity(c.EGL_NONE);
    const image = api.eglCreateImage(s.egl, null, c.EGL_LINUX_DMA_BUF_EXT, null, &attributes) orelse return error.GpuRefusedMemory;
    defer _ = api.eglDestroyImage(s.egl, image);

    api.glGenTextures(1, &t.texture);
    api.glBindTexture(c.GL_TEXTURE_2D, t.texture);
    s.imageToTexture(c.GL_TEXTURE_2D, image);
    api.glTexParameteri(c.GL_TEXTURE_2D, c.GL_TEXTURE_MIN_FILTER, c.GL_LINEAR);
    api.glGenFramebuffers(1, &t.framebuffer);
    api.glBindFramebuffer(c.GL_FRAMEBUFFER, t.framebuffer);
    api.glFramebufferTexture2D(c.GL_FRAMEBUFFER, c.GL_COLOR_ATTACHMENT0, c.GL_TEXTURE_2D, t.texture, 0);
    if (api.glCheckFramebufferStatus(c.GL_FRAMEBUFFER) != c.GL_FRAMEBUFFER_COMPLETE) return error.GpuRefusedMemory;
    return t;
}

pub const Inputs = struct { width: u32, height: u32, frame: u31, seconds: f64, pointer: ?[2]f32 = null, hole: u16 = 0 };

pub fn draw(s: Shader, to: Texture, previous: ?Texture, in: Inputs) void {
    const width: f32 = @floatFromInt(in.width);
    const height: f32 = @floatFromInt(in.height);
    api.glBindFramebuffer(c.GL_FRAMEBUFFER, to.framebuffer);
    api.glBindTexture(c.GL_TEXTURE_2D, if (previous) |last| last.texture else 0);
    api.glViewport(0, 0, @intCast(in.width), @intCast(in.height));
    api.glUniform1f(s.time, @floatCast(in.seconds));
    api.glUniform1i(s.frame, in.frame);
    api.glUniform2f(s.resolution, width, height);
    api.glUniform1f(s.hole, @floatFromInt(in.hole));
    // OpenGL counts from the bottom.
    if (in.pointer) |at| api.glUniform2f(s.pointer, at[0], height - at[1]) else api.glUniform2f(s.pointer, -1, -1);
    api.glDrawArrays(c.GL_TRIANGLES, 0, 3);
    // Waits until the picture is done, as not every driver makes the compositor wait for that. With
    // a fence the program sleeps meanwhile. glFinish, for drivers without, may keep a CPU core busy.
    const done = api.eglCreateSync(s.egl, c.EGL_SYNC_FENCE, null);
    if (api.eglClientWaitSync(s.egl, done, c.EGL_SYNC_FLUSH_COMMANDS_BIT, c.EGL_FOREVER) != c.EGL_CONDITION_SATISFIED) api.glFinish();
    _ = api.eglDestroySync(s.egl, done);
}

/// How long a moving shader has run when a still wallpaper shows it. Life starts as noise.
const still_after = 10;

/// Memory of the GPU's own, which the compositor can't show: for pictures that are read back.
pub fn plainTexture(width: u32, height: u32) !Texture {
    var t: Texture = .{ .bo = undefined, .modifier = 0, .planes = 0 };
    api.glGenTextures(1, &t.texture);
    api.glBindTexture(c.GL_TEXTURE_2D, t.texture);
    api.glTexImage2D(c.GL_TEXTURE_2D, 0, c.GL_RGB8, @intCast(width), @intCast(height), 0, c.GL_RGB, c.GL_UNSIGNED_BYTE, null);
    api.glTexParameteri(c.GL_TEXTURE_2D, c.GL_TEXTURE_MIN_FILTER, c.GL_LINEAR);
    api.glGenFramebuffers(1, &t.framebuffer);
    api.glBindFramebuffer(c.GL_FRAMEBUFFER, t.framebuffer);
    api.glFramebufferTexture2D(c.GL_FRAMEBUFFER, c.GL_COLOR_ATTACHMENT0, c.GL_TEXTURE_2D, t.texture, 0);
    if (api.glCheckFramebufferStatus(c.GL_FRAMEBUFFER) != c.GL_FRAMEBUFFER_COMPLETE) {
        freePlain(t);
        return error.OutOfGpuMemory;
    }
    return t;
}

/// One of `plainTexture`, which has no memory that the compositor shares.
pub fn freePlain(t: Texture) void {
    api.glDeleteFramebuffers(1, &t.framebuffer);
    api.glDeleteTextures(1, &t.texture);
}

/// Draws a wallpaper that doesn't move into plain memory, without the compositor.
pub fn drawStill(s: Shader, pixels: []u32, stride: u32, width: u32, height: u32, options: Options) !void {
    var textures: [2]Texture = undefined;
    for (&textures) |*t| t.* = try plainTexture(width, height);
    const fps: u31 = if (options.fps == 0) 60 else options.fps;
    const last = still_after * fps;
    // Only one that builds on its earlier pictures needs them drawn.
    const first = if (s.previous) 0 else last;
    for (first..last + 1) |i| {
        const frame: u31 = @intCast(i);
        s.draw(textures[i % 2], if (i == first) null else textures[(i + 1) % 2], .{
            .width = width,
            .height = height,
            .frame = frame,
            .seconds = @as(f64, @floatFromInt(frame)) / @as(f64, @floatFromInt(fps)),
        });
    }
    copy(textures[last % 2], pixels, stride, width, height);
}

/// Reads a picture back as a canvas in a browser has it: red, green, blue and an opaque alpha, a byte
/// each, from the top left.
pub fn readRgba(from: Texture, rgba: []u8, width: u32, height: u32) void {
    api.glBindFramebuffer(c.GL_FRAMEBUFFER, from.framebuffer);
    api.glPixelStorei(c.GL_PACK_ROW_LENGTH, 0);
    api.glPixelStorei(c.GL_PACK_ALIGNMENT, 1);
    api.glReadPixels(0, 0, @intCast(width), @intCast(height), c.GL_RGBA, c.GL_UNSIGNED_BYTE, rgba.ptr);
    // What a shader writes to alpha doesn't show on the desktop either.
    for (0..rgba.len / 4) |i| rgba[i * 4 + 3] = 255;
    // It has the lowest row first.
    const row = @as(usize, width) * 4;
    for (0..height / 2) |y| {
        const other = height - 1 - y;
        for (rgba[y * row ..][0..row], rgba[other * row ..][0..row]) |*a, *b| std.mem.swap(u8, a, b);
    }
}

/// Reads a picture back, as 0xRRGGBB from the top left.
pub fn copy(from: Texture, pixels: []u32, stride: u32, width: u32, height: u32) void {
    api.glBindFramebuffer(c.GL_FRAMEBUFFER, from.framebuffer);
    api.glPixelStorei(c.GL_PACK_ROW_LENGTH, @intCast(stride));
    api.glReadPixels(0, 0, @intCast(width), @intCast(height), c.GL_RGBA, c.GL_UNSIGNED_BYTE, pixels.ptr);
    // It has red first, and the lowest row.
    for (pixels) |*pixel| pixel.* = @byteSwap(pixel.*) >> 8;
    for (0..height / 2) |y| {
        const other = height - 1 - y;
        for (pixels[y * stride ..][0..width], pixels[other * stride ..][0..width]) |*a, *b| std.mem.swap(u32, a, b);
    }
}
