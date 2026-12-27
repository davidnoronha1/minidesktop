const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const aerogel = b.dependency("aerogel", .{ .target = target, .optimize = optimize });

    const plain = program(b, "md-wallpaper", target, optimize, aerogel, false);
    b.installArtifact(plain);

    // Needs the headers and libraries of EGL, OpenGL ES and GBM.
    const shader = program(b, "md-wallpaper-shader", target, optimize, aerogel, true);
    b.step("shader", "Build md-wallpaper-shader").dependOn(&b.addInstallArtifact(shader, .{}).step);

    // Compiles without writing a binary, for `make watch`. Its own artifact: the installed one would
    // be linked and, under --watch -fincremental, not copied again (Zig 0.17.1).
    const check = b.addExecutable(.{ .name = "md-wallpaper", .root_module = plain.root_module });
    b.step("check", "Check that md-wallpaper compiles").dependOn(&check.step);

    const tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("test.zig"),
        .target = target,
        .optimize = optimize,
    }) });
    b.step("test", "Run unit tests").dependOn(&b.addRunArtifact(tests).step);
}

/// md-wallpaper draws on the CPU, without any libraries. With `gpu` it draws with a shader instead.
fn program(b: *std.Build, name: []const u8, target: std.Build.ResolvedTarget, optimize: std.lang.OptimizeMode, aerogel: *std.Build.Dependency, gpu: bool) *std.Build.Step.Compile {
    const module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = optimize == .fast or optimize == .small,
    });
    module.addImport("wayland", aerogel.module("wayland"));
    const options = b.addOptions();
    options.addOption(bool, "gpu", gpu);
    module.addOptions("build_options", options);
    if (gpu) {
        const headers = b.addTranslateC(.{ .root_source_file = b.path("src/gpu.h"), .target = target, .optimize = optimize });
        module.addImport("gpu", headers.createModule());
        module.addAnonymousImport("life.frag", .{ .root_source_file = b.path("shaders/life.frag") });
        module.link_libc = true;
        for ([_][]const u8{ "EGL", "GLESv2", "gbm" }) |library| module.linkSystemLibrary(library, .{});
    }
    return b.addExecutable(.{ .name = name, .root_module = module });
}
