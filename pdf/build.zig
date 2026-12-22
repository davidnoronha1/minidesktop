const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const aerogel_dep = b.dependency("aerogel", .{
        .target = target,
        .optimize = optimize,
    });

    // 1. Thin launcher executable linking aerogel as a Zig library.
    const exe = b.addExecutable(.{
        .name = "md-pdf",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        }),
    });
    exe.root_module.addImport("aerogel", aerogel_dep.module("aerogel"));
    b.installArtifact(exe);

    // 2. Native microapp shared library using aerogel's pure-Zig SDK.
    const aerogel_sdk_mod = b.createModule(.{
        .root_source_file = aerogel_dep.path("runtime/aerogel.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    const native_mod = b.createModule(.{
        .root_source_file = b.path("native/src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    native_mod.addImport("aerogel", aerogel_sdk_mod);

    const native_lib = b.addLibrary(.{
        .name = "native",
        .root_module = native_mod,
        .linkage = .dynamic,
    });
    b.installArtifact(native_lib);

    // 3. Unit tests for native file I/O logic (atomic save, conflict detection, stat).
    const test_mod = b.createModule(.{
        .root_source_file = b.path("native/src/main.zig"),
        .target = target,
        .optimize = .Debug,
        .link_libc = true,
    });
    test_mod.addImport("aerogel", aerogel_sdk_mod);
    const native_tests = b.addTest(.{
        .root_module = test_mod,
    });
    const run_native_tests = b.addRunArtifact(native_tests);

    const test_step = b.step("test", "Run md-pdf native tests");
    test_step.dependOn(&run_native_tests.step);
}
