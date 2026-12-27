//! Draws with a GLSL ES fragment shader, into memory the compositor's GPU reads directly. Only in
//! md-wallpaper-shader: it needs the graphics driver's libraries.
//!
//! A shader gets whichever of these it declares:
//!   uniform float time;             seconds since the start
//!   uniform int frame;              pictures drawn before this one
//!   uniform vec2 resolution;        of the screen, in pixels
//!   uniform sampler2D previous;     the last picture, black in frame 0

const std = @import("std");
const linux = std.os.linux;
const c = @import("gpu");
const Shader = @This();

gbm: *c.gbm_device,
egl: c.EGLDisplay,
/// The memory layouts to choose from.
modifiers: []const u64,
/// An extension, which the libraries don't export.
imageToTexture: *const fn (c.GLenum, c.EGLImage) callconv(.c) void,
time: c.GLint,
frame: c.GLint,
resolution: c.GLint,
moves: bool,

pub const format = c.GBM_FORMAT_XRGB8888;

/// One triangle that covers the screen.
const vertex = "void main() { gl_Position = vec4(vec2(gl_VertexID & 1, gl_VertexID >> 1) * 4.0 - 1.0, 0, 1); }";

/// `device` is the compositor's GPU, and `modifiers` the memory layouts it can show.
pub fn init(arena: std.mem.Allocator, source: [:0]const u8, device: linux.fd_t, modifiers: []const u64) !Shader {
    const gbm = c.gbm_create_device(device) orelse return error.NoGbm;
    const egl = c.eglGetPlatformDisplay(c.EGL_PLATFORM_GBM_KHR, gbm, null);
    if (c.eglInitialize(egl, null, null) == 0) return error.NoEgl;
    _ = c.eglBindAPI(c.EGL_OPENGL_ES_API);
    const context = c.eglCreateContext(egl, null, null, &[_]c.EGLint{ c.EGL_CONTEXT_MAJOR_VERSION, 3, c.EGL_NONE });
    if (c.eglMakeCurrent(egl, null, null, context) == 0) return error.NoOpenGlEs3;

    // Both have to have the same #version.
    const version = source[0 .. std.mem.findScalar(u8, source, '\n') orelse source.len];
    const program = c.glCreateProgram();
    try compile(program, c.GL_VERTEX_SHADER, try std.fmt.allocPrintSentinel(arena, "{s}\n{s}", .{ version, vertex }, 0));
    try compile(program, c.GL_FRAGMENT_SHADER, source);
    c.glLinkProgram(program);
    var linked: c.GLint = 0;
    c.glGetProgramiv(program, c.GL_LINK_STATUS, &linked);
    if (linked == 0) return error.ShaderDoesNotLink;
    c.glUseProgram(program);

    // Ones in several parts would need more code to pass on.
    var simple: std.ArrayList(u64) = .empty;
    for (modifiers) |modifier| {
        if (c.gbm_device_get_format_modifier_plane_count(gbm, format, modifier) == 1) try simple.append(arena, modifier);
    }
    var s: Shader = .{
        .gbm = gbm,
        .egl = egl,
        .modifiers = simple.items,
        .imageToTexture = @ptrCast(c.eglGetProcAddress("glEGLImageTargetTexture2DOES") orelse return error.NoDmabufs),
        .time = c.glGetUniformLocation(program, "time"),
        .frame = c.glGetUniformLocation(program, "frame"),
        .resolution = c.glGetUniformLocation(program, "resolution"),
        .moves = undefined,
    };
    s.moves = s.time >= 0 or s.frame >= 0 or c.glGetUniformLocation(program, "previous") >= 0;
    return s;
}

fn compile(program: c.GLuint, kind: c.GLenum, source: [*c]const u8) !void {
    const shader = c.glCreateShader(kind);
    c.glShaderSource(shader, 1, &source, null);
    c.glCompileShader(shader);
    c.glAttachShader(program, shader);
    var compiled: c.GLint = 0;
    c.glGetShaderiv(shader, c.GL_COMPILE_STATUS, &compiled);
    if (compiled != 0) return;
    var log: [4096:0]u8 = @splat(0);
    c.glGetShaderInfoLog(shader, log.len, null, &log);
    std.log.err("{s}", .{std.mem.sliceTo(&log, 0)});
    return error.ShaderDoesNotCompile;
}

/// The memory of one picture.
pub const Texture = struct {
    bo: *c.gbm_bo,
    fd: linux.fd_t,
    stride: u32,
    modifier: u64,
    texture: c.GLuint = 0,
    framebuffer: c.GLuint = 0,

    pub fn deinit(t: Texture) void {
        c.glDeleteFramebuffers(1, &t.framebuffer);
        c.glDeleteTextures(1, &t.texture);
        _ = linux.close(t.fd);
        c.gbm_bo_destroy(t.bo);
    }
};

pub fn newTexture(s: Shader, width: u32, height: u32) !Texture {
    const bo = c.gbm_bo_create_with_modifiers2(s.gbm, width, height, format, s.modifiers.ptr, @intCast(s.modifiers.len), c.GBM_BO_USE_RENDERING) orelse return error.OutOfGpuMemory;
    var t: Texture = .{ .bo = bo, .fd = c.gbm_bo_get_fd(bo), .stride = c.gbm_bo_get_stride(bo), .modifier = c.gbm_bo_get_modifier(bo) };
    errdefer t.deinit();

    const image = c.eglCreateImage(s.egl, null, c.EGL_LINUX_DMA_BUF_EXT, null, &[_]c.EGLAttrib{
        c.EGL_WIDTH,                          width,
        c.EGL_HEIGHT,                         height,
        c.EGL_LINUX_DRM_FOURCC_EXT,           format,
        c.EGL_DMA_BUF_PLANE0_FD_EXT,          t.fd,
        c.EGL_DMA_BUF_PLANE0_OFFSET_EXT,      0,
        c.EGL_DMA_BUF_PLANE0_PITCH_EXT,       t.stride,
        c.EGL_DMA_BUF_PLANE0_MODIFIER_LO_EXT, @as(u32, @truncate(t.modifier)),
        c.EGL_DMA_BUF_PLANE0_MODIFIER_HI_EXT, @as(u32, @truncate(t.modifier >> 32)),
        c.EGL_NONE,
    }) orelse return error.GpuRefusedMemory;
    defer _ = c.eglDestroyImage(s.egl, image);

    c.glGenTextures(1, &t.texture);
    c.glBindTexture(c.GL_TEXTURE_2D, t.texture);
    s.imageToTexture(c.GL_TEXTURE_2D, image);
    c.glTexParameteri(c.GL_TEXTURE_2D, c.GL_TEXTURE_MIN_FILTER, c.GL_LINEAR);
    c.glGenFramebuffers(1, &t.framebuffer);
    c.glBindFramebuffer(c.GL_FRAMEBUFFER, t.framebuffer);
    c.glFramebufferTexture2D(c.GL_FRAMEBUFFER, c.GL_COLOR_ATTACHMENT0, c.GL_TEXTURE_2D, t.texture, 0);
    if (c.glCheckFramebufferStatus(c.GL_FRAMEBUFFER) != c.GL_FRAMEBUFFER_COMPLETE) return error.GpuRefusedMemory;
    return t;
}

pub fn draw(s: Shader, to: Texture, previous: ?Texture, width: u32, height: u32, frame: u31, seconds: f64) void {
    c.glBindFramebuffer(c.GL_FRAMEBUFFER, to.framebuffer);
    c.glBindTexture(c.GL_TEXTURE_2D, if (previous) |last| last.texture else 0);
    c.glViewport(0, 0, @intCast(width), @intCast(height));
    c.glUniform1f(s.time, @floatCast(seconds));
    c.glUniform1i(s.frame, frame);
    c.glUniform2f(s.resolution, @floatFromInt(width), @floatFromInt(height));
    c.glDrawArrays(c.GL_TRIANGLES, 0, 3);
    // NVIDIA's driver doesn't make the compositor wait for the picture to be done.
    c.glFinish();
}
