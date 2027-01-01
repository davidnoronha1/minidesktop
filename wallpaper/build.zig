const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const aerogel = b.dependency("aerogel", .{ .target = target, .optimize = optimize });

    const module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = optimize == .fast or optimize == .small,
        // For dlopen: the graphics driver is only loaded to draw with a shader.
        .link_libc = true,
    });
    module.addImport("wayland", aerogel.module("wayland"));
    // Only the headers of EGL, OpenGL ES and GBM. See Api in Shader.zig.
    const headers = b.addTranslateC(.{ .root_source_file = b.path("src/gpu.h"), .target = target, .optimize = optimize });
    module.addImport("gpu", headers.createModule());
    module.addAnonymousImport("life.frag", .{ .root_source_file = b.path("shaders/life.frag") });
    b.installArtifact(b.addExecutable(.{ .name = "md-wallpaper", .root_module = module }));

    // What its window calls to start it, for window/. aerogel loads it.
    const window = b.createModule(.{
        .root_source_file = b.path("window/native.zig"),
        .target = target,
        .optimize = optimize,
        .strip = optimize == .fast or optimize == .small,
        .link_libc = true,
    });
    window.addAnonymousImport("aerogel", .{ .root_source_file = aerogel.path("runtime/aerogel.zig") });
    window.addAnonymousImport("socket", .{ .root_source_file = b.path("src/socket.zig") });
    b.installArtifact(b.addLibrary(.{ .name = "md-wallpaper-window", .root_module = window, .linkage = .dynamic }));

    // Compiles without writing a binary, for `make watch`. Its own artifact: the installed one would
    // be linked and, under --watch -fincremental, not copied again (Zig 0.17.1).
    const check = b.addExecutable(.{ .name = "md-wallpaper", .root_module = module });
    b.step("check", "Check that md-wallpaper compiles").dependOn(&check.step);

    const tests = b.createModule(.{ .root_source_file = b.path("test.zig"), .target = target, .optimize = optimize });
    tests.addAnonymousImport("life.frag", .{ .root_source_file = b.path("shaders/life.frag") });
    b.step("test", "Run unit tests").dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = tests })).step);
}
