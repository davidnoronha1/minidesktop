const std = @import("std");
const sz = @import("sevenzip_sources.zig");

const sevenzip_root = "vendor/7zip";

/// libfuse3 include directories, from pkg-config (fuse3-devel).
fn fuseIncludeDirs(b: *std.Build) []const []const u8 {
    const out = b.run(&.{ "pkg-config", "--cflags", "fuse3" });
    var dirs: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeAny(u8, out, " \t\r\n");
    while (it.next()) |tok| {
        if (std.mem.startsWith(u8, tok, "-I")) dirs.append(b.allocator, tok[2..]) catch @panic("OOM");
    }
    return dirs.toOwnedSlice(b.allocator) catch @panic("OOM");
}

/// Wires libfuse3 into a module that calls it: headers, the C shim and the library.
fn addFuse(b: *std.Build, m: *std.Build.Module, flags: []const []const u8) void {
    for (fuseIncludeDirs(b)) |dir| m.addIncludePath(.{ .cwd_relative = dir });
    m.addCSourceFiles(.{ .files = &.{"src/fuse_shim.c"}, .flags = flags });
    m.linkSystemLibrary("fuse3", .{});
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const enable_rar = b.option(bool, "rar", "Include RAR codecs/handlers (LGPL + unRAR restriction)") orelse true;

    const c_flags_base: []const []const u8 = &.{
        "-D_REENTRANT",
        "-D_FILE_OFFSET_BITS=64",
        "-D_LARGEFILE_SOURCE",
        "-DZ7_EXTERNAL_CODECS",
        "-fPIC",
        "-fno-sanitize=undefined",
        "-Wno-everything",
    };

    const c_flags_norar: []const []const u8 = &.{
        "-D_REENTRANT",
        "-D_FILE_OFFSET_BITS=64",
        "-D_LARGEFILE_SOURCE",
        "-DZ7_EXTERNAL_CODECS",
        "-DDISABLE_RAR",
        "-DDISABLE_RAR_COMPRESS",
        "-fPIC",
        "-fno-sanitize=undefined",
        "-Wno-everything",
    };

    const cpp_flags_base: []const []const u8 = &.{
        "-std=c++17",
        "-D_REENTRANT",
        "-D_FILE_OFFSET_BITS=64",
        "-D_LARGEFILE_SOURCE",
        "-DZ7_EXTERNAL_CODECS",
        "-fPIC",
        "-fno-sanitize=undefined",
        "-Wno-everything",
    };

    const cpp_flags_norar: []const []const u8 = &.{
        "-std=c++17",
        "-D_REENTRANT",
        "-D_FILE_OFFSET_BITS=64",
        "-D_LARGEFILE_SOURCE",
        "-DZ7_EXTERNAL_CODECS",
        "-DDISABLE_RAR",
        "-DDISABLE_RAR_COMPRESS",
        "-fPIC",
        "-fno-sanitize=undefined",
        "-Wno-everything",
    };

    const c_flags = if (enable_rar) c_flags_base else c_flags_norar;
    const cpp_flags = if (enable_rar) cpp_flags_base else cpp_flags_norar;

    // Build Format7zF as a static library artifact (zig-out/lib/lib7z.a)
    // suitable for LGPL relinking inspection as well as linking into md-archive.
    const c_tc = b.addTranslateC(.{
        .root_source_file = b.path("src/c_all.h"),
        .target = target,
        .optimize = optimize,
    });
    c_tc.addIncludePath(b.path("src"));
    for (fuseIncludeDirs(b)) |dir| c_tc.addIncludePath(.{ .cwd_relative = dir });
    const c_mod = c_tc.createModule();

    const lib7z_mod = b.createModule(.{
        .root_source_file = b.path("src/lib7z_root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .link_libcpp = true,
    });
    lib7z_mod.addCSourceFiles(.{
        .root = b.path(sevenzip_root),
        .files = sz.c_sources,
        .flags = c_flags,
    });
    lib7z_mod.addCSourceFiles(.{
        .root = b.path(sevenzip_root),
        .files = sz.cpp_sources,
        .flags = cpp_flags,
    });
    if (enable_rar) {
        lib7z_mod.addCSourceFiles(.{
            .root = b.path(sevenzip_root),
            .files = sz.rar_cpp_sources,
            .flags = cpp_flags,
        });
    }
    lib7z_mod.addIncludePath(b.path(sevenzip_root ++ "/CPP/7zip/Bundles/Format7zF"));
    lib7z_mod.addCSourceFiles(.{
        .files = &.{"src/shim.cpp"},
        .flags = cpp_flags,
    });
    lib7z_mod.addIncludePath(b.path("src"));
    lib7z_mod.addImport("c", c_mod);

    const lib7z = b.addLibrary(.{
        .name = "7z",
        .linkage = .static,
        .root_module = lib7z_mod,
    });
    b.installArtifact(lib7z);

    // Note: 7-Zip registers archive handlers and codecs via static C++ constructors
    // (REGISTER_ARC_I / REGISTER_CODEC_E). Linking them directly into the executable
    // module avoids dead-stripping unreferenced archive members.
    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .link_libcpp = true,
    });
    exe_mod.addIncludePath(b.path("src"));
    exe_mod.addImport("c", c_mod);
    addFuse(b, exe_mod, c_flags);
    exe_mod.addIncludePath(b.path(sevenzip_root ++ "/CPP/7zip/Bundles/Format7zF"));
    exe_mod.addCSourceFiles(.{
        .root = b.path(sevenzip_root),
        .files = sz.c_sources,
        .flags = c_flags,
    });
    exe_mod.addCSourceFiles(.{
        .root = b.path(sevenzip_root),
        .files = sz.cpp_sources,
        .flags = cpp_flags,
    });
    if (enable_rar) {
        exe_mod.addCSourceFiles(.{
            .root = b.path(sevenzip_root),
            .files = sz.rar_cpp_sources,
            .flags = cpp_flags,
        });
    }
    exe_mod.addCSourceFiles(.{
        .files = &.{"src/shim.cpp"},
        .flags = cpp_flags,
    });

    const exe = b.addExecutable(.{
        .name = "md-archive",
        .root_module = exe_mod,
    });
    exe.root_module.linkSystemLibrary("pthread", .{});
    exe.root_module.linkSystemLibrary("dl", .{});
    b.installArtifact(exe);

    // Unit tests
    const test_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .link_libcpp = true,
    });
    test_mod.addIncludePath(b.path("src"));
    test_mod.addImport("c", c_mod);
    addFuse(b, test_mod, c_flags);
    test_mod.addIncludePath(b.path(sevenzip_root ++ "/CPP/7zip/Bundles/Format7zF"));
    test_mod.addCSourceFiles(.{
        .root = b.path(sevenzip_root),
        .files = sz.c_sources,
        .flags = c_flags,
    });
    test_mod.addCSourceFiles(.{
        .root = b.path(sevenzip_root),
        .files = sz.cpp_sources,
        .flags = cpp_flags,
    });
    if (enable_rar) {
        test_mod.addCSourceFiles(.{
            .root = b.path(sevenzip_root),
            .files = sz.rar_cpp_sources,
            .flags = cpp_flags,
        });
    }
    test_mod.addCSourceFiles(.{
        .files = &.{"src/shim.cpp"},
        .flags = cpp_flags,
    });
    test_mod.linkSystemLibrary("pthread", .{});
    test_mod.linkSystemLibrary("dl", .{});

    const unit_tests = b.addTest(.{
        .root_module = test_mod,
    });
    const run_unit_tests = b.addRunArtifact(unit_tests);
    const test_step = b.step("test", "Run Zig unit tests");
    test_step.dependOn(&run_unit_tests.step);
}
