const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = .ReleaseSmall });

    const aerogel_dep = b.dependency("aerogel", .{
        .target = target,
        .optimize = optimize,
    });

    // Thin launcher: hands the web bundle to the shared aerogel daemon.
    const exe = b.addExecutable(.{
        .name = "md-wallpaper",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        }),
    });
    exe.root_module.addImport("aerogel", aerogel_dep.module("aerogel"));
    b.installArtifact(exe);
}
