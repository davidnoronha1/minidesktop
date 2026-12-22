const std = @import("std");

/// Header translation for libwayland-client and the xdg-output glue that
/// wayland-scanner generates from the installed protocol XML.
fn waylandModule(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    const pkgdata = std.mem.trim(u8, b.run(&.{ "pkg-config", "--variable=pkgdatadir", "wayland-protocols" }), " \r\n\t");
    const xdg_xml = b.pathJoin(&.{ pkgdata, "unstable", "xdg-output", "xdg-output-unstable-v1.xml" });

    const header_gen = b.addSystemCommand(&.{ "wayland-scanner", "client-header" });
    header_gen.addArg(xdg_xml);
    const xdg_header = header_gen.addOutputFileArg("xdg-output-client-protocol.h");

    const code_gen = b.addSystemCommand(&.{ "wayland-scanner", "private-code" });
    code_gen.addArg(xdg_xml);
    const xdg_code = code_gen.addOutputFileArg("xdg-output-protocol.c");

    const tc = b.addTranslateC(.{
        .root_source_file = b.path("src/c/wayland.h"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    tc.addIncludePath(xdg_header.dirname());
    tc.linkSystemLibrary("wayland-client", .{});
    const mod = tc.createModule();
    mod.addCSourceFile(.{ .file = xdg_code });
    return mod;
}

/// Header translation only: x11.zig dlopens libX11/libXrandr at runtime.
fn x11Module(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    const tc = b.addTranslateC(.{
        .root_source_file = b.path("src/c/x11.h"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    return tc.createModule();
}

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
    const wl_mod = waylandModule(b, target, optimize);
    const x11_mod = x11Module(b, target, optimize);
    exe.root_module.addImport("wayland_c", wl_mod);
    exe.root_module.addImport("x11_c", x11_mod);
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
            .imports = &.{
                .{ .name = "wayland_c", .module = wl_mod },
                .{ .name = "x11_c", .module = x11_mod },
            },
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
            .imports = &.{.{ .name = "wayland_c", .module = wl_mod }},
        }),
    });
    test_step.dependOn(&b.addRunArtifact(wayland_test).step);

    const x11_test = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/x11.zig"),
            .target = target,
            .optimize = .Debug,
            .link_libc = true,
            .imports = &.{.{ .name = "x11_c", .module = x11_mod }},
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
