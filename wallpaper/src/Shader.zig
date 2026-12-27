//! Draws with a GLSL ES fragment shader, into memory the compositor's GPU reads directly. Only in
//! md-wallpaper-shader: it needs the graphics driver's libraries.
//!
//! A shader gets whichever of these it declares:
//!   uniform float time;             seconds since the start
//!   uniform int frame;              pictures drawn before this one
//!   uniform vec2 resolution;        of the screen, in pixels
//!   uniform vec2 pointer;           where the mouse is, in pixels, or negative while it is elsewhere
//!   uniform float hole;             the radius of the hole to make around it, in pixels, from --hole
//!   uniform sampler2D previous;     the last picture, black in frame 0. Repeats past its edges.

const std = @import("std");
const linux = std.os.linux;
const c = @import("gpu");
const Shader = @This();

gbm: *c.gbm_device,
egl: c.EGLDisplay,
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
moves: bool,

pub const format = c.GBM_FORMAT_XRGB8888;
/// In place of a modifier: a layout only the driver knows, which it recognises in the compositor.
pub const implicit_modifier: u64 = (1 << 56) - 1;

/// One triangle that covers the screen.
const vertex = "void main() { gl_Position = vec4(vec2(gl_VertexID & 1, gl_VertexID >> 1) * 4.0 - 1.0, 0, 1); }";

/// `device` is the compositor's GPU, and `modifiers` and `implicit` the memory layouts it can show.
pub fn init(arena: std.mem.Allocator, source: [:0]const u8, device: linux.fd_t, modifiers: []const u64, implicit: bool) !Shader {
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
    c.glReleaseShaderCompiler();

    var s: Shader = .{
        .gbm = gbm,
        .egl = egl,
        .modifiers = modifiers,
        .implicit = implicit,
        .imageToTexture = @ptrCast(c.eglGetProcAddress("glEGLImageTargetTexture2DOES") orelse return error.NoDmabufs),
        .time = c.glGetUniformLocation(program, "time"),
        .frame = c.glGetUniformLocation(program, "frame"),
        .resolution = c.glGetUniformLocation(program, "resolution"),
        .pointer = c.glGetUniformLocation(program, "pointer"),
        .hole = c.glGetUniformLocation(program, "hole"),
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
    modifier: u64,
    /// The parts it is in: compressed layouts have the pixels in one, and what is compressed in others.
    planes: usize,
    fds: [4]linux.fd_t = @splat(-1),
    offsets: [4]u32 = @splat(0),
    strides: [4]u32 = @splat(0),
    texture: c.GLuint = 0,
    framebuffer: c.GLuint = 0,

    pub fn deinit(t: Texture) void {
        c.glDeleteFramebuffers(1, &t.framebuffer);
        c.glDeleteTextures(1, &t.texture);
        for (t.fds[0..t.planes]) |fd| _ = linux.close(fd);
        c.gbm_bo_destroy(t.bo);
    }
};

pub fn newTexture(s: Shader, width: u32, height: u32) !Texture {
    var modifier: u64 = undefined;
    const bo = if (c.gbm_bo_create_with_modifiers2(s.gbm, width, height, format, s.modifiers.ptr, @intCast(s.modifiers.len), c.GBM_BO_USE_RENDERING)) |bo| bo: {
        modifier = c.gbm_bo_get_modifier(bo);
        break :bo bo;
    } else bo: {
        // Older drivers have no modifiers.
        modifier = implicit_modifier;
        if (!s.implicit) return error.NoCommonMemoryLayout;
        break :bo c.gbm_bo_create(s.gbm, width, height, format, c.GBM_BO_USE_RENDERING) orelse return error.OutOfGpuMemory;
    };
    var t: Texture = .{ .bo = bo, .modifier = modifier, .planes = @intCast(c.gbm_bo_get_plane_count(bo)) };
    errdefer t.deinit();

    var attributes: [6 + 4 * 10 + 1]c.EGLAttrib = undefined;
    var list: std.ArrayList(c.EGLAttrib) = .initBuffer(&attributes);
    list.appendSliceAssumeCapacity(&.{ c.EGL_WIDTH, width, c.EGL_HEIGHT, height, c.EGL_LINUX_DRM_FOURCC_EXT, format });
    // The offset and the pitch are numbered after the descriptor, and the modifier's high half after the low.
    const fd_names = [4]c.EGLAttrib{ c.EGL_DMA_BUF_PLANE0_FD_EXT, c.EGL_DMA_BUF_PLANE1_FD_EXT, c.EGL_DMA_BUF_PLANE2_FD_EXT, c.EGL_DMA_BUF_PLANE3_FD_EXT };
    const modifier_names = [4]c.EGLAttrib{ c.EGL_DMA_BUF_PLANE0_MODIFIER_LO_EXT, c.EGL_DMA_BUF_PLANE1_MODIFIER_LO_EXT, c.EGL_DMA_BUF_PLANE2_MODIFIER_LO_EXT, c.EGL_DMA_BUF_PLANE3_MODIFIER_LO_EXT };
    for (fd_names[0..t.planes], modifier_names[0..t.planes], 0..) |fd, low, i| {
        const plane: c_int = @intCast(i);
        t.fds[i] = c.gbm_bo_get_fd_for_plane(bo, plane);
        t.offsets[i] = c.gbm_bo_get_offset(bo, plane);
        t.strides[i] = c.gbm_bo_get_stride_for_plane(bo, plane);
        list.appendSliceAssumeCapacity(&.{ fd, t.fds[i], fd + 1, t.offsets[i], fd + 2, t.strides[i] });
        if (modifier != implicit_modifier) list.appendSliceAssumeCapacity(&.{ low, @as(u32, @truncate(modifier)), low + 1, @as(u32, @truncate(modifier >> 32)) });
    }
    list.appendAssumeCapacity(c.EGL_NONE);
    const image = c.eglCreateImage(s.egl, null, c.EGL_LINUX_DMA_BUF_EXT, null, &attributes) orelse return error.GpuRefusedMemory;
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

pub const Inputs = struct { width: u32, height: u32, frame: u31, seconds: f64, pointer: ?[2]f32 = null, hole: u16 = 0 };

pub fn draw(s: Shader, to: Texture, previous: ?Texture, in: Inputs) void {
    const width: f32 = @floatFromInt(in.width);
    const height: f32 = @floatFromInt(in.height);
    c.glBindFramebuffer(c.GL_FRAMEBUFFER, to.framebuffer);
    c.glBindTexture(c.GL_TEXTURE_2D, if (previous) |last| last.texture else 0);
    c.glViewport(0, 0, @intCast(in.width), @intCast(in.height));
    c.glUniform1f(s.time, @floatCast(in.seconds));
    c.glUniform1i(s.frame, in.frame);
    c.glUniform2f(s.resolution, width, height);
    c.glUniform1f(s.hole, @floatFromInt(in.hole));
    // OpenGL counts from the bottom.
    if (in.pointer) |at| c.glUniform2f(s.pointer, at[0], height - at[1]) else c.glUniform2f(s.pointer, -1, -1);
    c.glDrawArrays(c.GL_TRIANGLES, 0, 3);
    // Waits until the picture is done, as not every driver makes the compositor wait for that. With
    // a fence the program sleeps meanwhile. glFinish, for drivers without, may keep a CPU core busy.
    const done = c.eglCreateSync(s.egl, c.EGL_SYNC_FENCE, null);
    if (c.eglClientWaitSync(s.egl, done, c.EGL_SYNC_FLUSH_COMMANDS_BIT, c.EGL_FOREVER) != c.EGL_CONDITION_SATISFIED) c.glFinish();
    _ = c.eglDestroySync(s.egl, done);
}
