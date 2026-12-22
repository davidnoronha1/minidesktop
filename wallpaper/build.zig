const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = .ReleaseSmall });

    const aerogel_dep = b.dependency("aerogel", .{
        .target = target,
        .optimize = optimize,
    });

    // 1. Thin launcher executable linking aerogel as a Zig library.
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

    // 3. Unit tests: swaybg math & quoting, output parsers, pixbuf parser, image metadata.
    const test_step = b.step("test", "Run md-wallpaper unit tests");

    const swaybg_test = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/swaybg.zig"),
            .target = target,
            .optimize = .Debug,
            .link_libc = true,
        }),
    });
    test_step.dependOn(&b.addRunArtifact(swaybg_test).step);

    const outputs_test = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/outputs.zig"),
            .target = target,
            .optimize = .Debug,
            .link_libc = true,
        }),
    });
    test_step.dependOn(&b.addRunArtifact(outputs_test).step);

    const session_test = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/session.zig"),
            .target = target,
            .optimize = .Debug,
            .link_libc = true,
        }),
    });
    test_step.dependOn(&b.addRunArtifact(session_test).step);

    const wayland_test = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/wayland.zig"),
            .target = target,
            .optimize = .Debug,
            .link_libc = true,
        }),
    });
    test_step.dependOn(&b.addRunArtifact(wayland_test).step);

    const x11_test = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/x11.zig"),
            .target = target,
            .optimize = .Debug,
            .link_libc = true,
        }),
    });
    test_step.dependOn(&b.addRunArtifact(x11_test).step);

    const pixbuf_test = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/pixbuf.zig"),
            .target = target,
            .optimize = .Debug,
            .link_libc = true,
        }),
    });
    test_step.dependOn(&b.addRunArtifact(pixbuf_test).step);

    const imgmeta_test = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("native/src/imgmeta.zig"),
            .target = target,
            .optimize = .Debug,
            .link_libc = true,
        }),
    });
    test_step.dependOn(&b.addRunArtifact(imgmeta_test).step);

    const native_test_mod = b.createModule(.{
        .root_source_file = b.path("native/src/main.zig"),
        .target = target,
        .optimize = .Debug,
        .link_libc = true,
    });
    native_test_mod.addImport("aerogel", aerogel_sdk_mod);
    const native_test = b.addTest(.{
        .root_module = native_test_mod,
    });
    test_step.dependOn(&b.addRunArtifact(native_test).step);
}
