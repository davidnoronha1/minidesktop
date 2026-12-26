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
fn addFuse(m: *std.Build.Module, fuse_dirs: []const []const u8, flags: []const []const u8) void {
    for (fuse_dirs) |dir| m.addIncludePath(.{ .cwd_relative = dir });
    m.addCSourceFiles(.{ .files = &.{"src/fuse_shim.c"}, .flags = flags });
    m.linkSystemLibrary("fuse3", .{});
}

const common_flags = [_][]const u8{
    "-D_REENTRANT",
    "-D_FILE_OFFSET_BITS=64",
    "-D_LARGEFILE_SOURCE",
    "-DZ7_EXTERNAL_CODECS",
    "-fPIC",
    "-fno-sanitize=undefined",
    "-Wno-everything",
};
const c_flags_base = common_flags;
const cpp_flags_base = [_][]const u8{"-std=c++17"} ++ common_flags;
const no_rar_flags = [_][]const u8{ "-DDISABLE_RAR", "-DDISABLE_RAR_COMPRESS" };

/// Adds the vendored 7-Zip sources and the C shim over them.
fn addSevenZip(b: *std.Build, m: *std.Build.Module, c_flags: []const []const u8, cpp_flags: []const []const u8, enable_rar: bool) void {
    const root = b.path(sevenzip_root);
    m.addIncludePath(b.path(sevenzip_root ++ "/CPP/7zip/Bundles/Format7zF"));
    m.addCSourceFiles(.{ .root = root, .files = sz.c_sources, .flags = c_flags });
    m.addCSourceFiles(.{ .root = root, .files = sz.cpp_sources, .flags = cpp_flags });
    if (enable_rar) m.addCSourceFiles(.{ .root = root, .files = sz.rar_cpp_sources, .flags = cpp_flags });
    m.addCSourceFiles(.{ .files = &.{"src/shim.cpp"}, .flags = cpp_flags });
}

const AppOptions = struct {
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    c_mod: *std.Build.Module,
    fuse_dirs: []const []const u8,
    c_flags: []const []const u8,
    cpp_flags: []const []const u8,
    enable_rar: bool,
};

/// The md-archive executable module.
fn appModule(b: *std.Build, o: AppOptions) *std.Build.Module {
    const m = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = o.target,
        .optimize = o.optimize,
        .link_libc = true,
        .link_libcpp = true,
    });
    m.addIncludePath(b.path("src"));
    m.addImport("c", o.c_mod);
    m.addAnonymousImport("desktop_actions", .{ .root_source_file = b.path("../md-shared/src/desktop_actions.zig") });
    addFuse(m, o.fuse_dirs, o.c_flags);
    // 7-Zip registers archive handlers and codecs via static C++ constructors
    // (REGISTER_ARC_I / REGISTER_CODEC_E). Linking them directly into the executable
    // module avoids dead-stripping unreferenced archive members.
    addSevenZip(b, m, o.c_flags, o.cpp_flags, o.enable_rar);
    m.linkSystemLibrary("pthread", .{});
    m.linkSystemLibrary("dl", .{});
    return m;
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const enable_rar = b.option(bool, "rar", "Include RAR codecs/handlers (LGPL + unRAR restriction)") orelse true;

    const c_flags: []const []const u8 = if (enable_rar) &c_flags_base else &(c_flags_base ++ no_rar_flags);
    const cpp_flags: []const []const u8 = if (enable_rar) &cpp_flags_base else &(cpp_flags_base ++ no_rar_flags);
    const fuse_dirs = fuseIncludeDirs(b);

    // Build Format7zF once as a static library artifact (zig-out/lib/lib7z.a)
    // suitable for LGPL relinking inspection as well as linking into md-archive.
    const c_tc = b.addTranslateC(.{
        .root_source_file = b.path("src/c_all.h"),
        .target = target,
        .optimize = optimize,
    });
    c_tc.addIncludePath(b.path("src"));
    for (fuse_dirs) |dir| c_tc.addIncludePath(.{ .cwd_relative = dir });
    const c_mod = c_tc.createModule();

    const lib7z_mod = b.createModule(.{
        .root_source_file = b.path("src/lib7z_root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .link_libcpp = true,
    });
    addSevenZip(b, lib7z_mod, c_flags, cpp_flags, enable_rar);
    lib7z_mod.addIncludePath(b.path("src"));
    lib7z_mod.addImport("c", c_mod);

    const lib7z = b.addLibrary(.{
        .name = "7z",
        .linkage = .static,
        .root_module = lib7z_mod,
    });
    const install_lib7z = b.addInstallArtifact(lib7z, .{});
    b.step("lib7z", "Build and install lib7z.a for LGPL relinking inspection").dependOn(&install_lib7z.step);

    const app_options: AppOptions = .{
        .target = target,
        .optimize = optimize,
        .c_mod = c_mod,
        .fuse_dirs = fuse_dirs,
        .c_flags = c_flags,
        .cpp_flags = cpp_flags,
        .enable_rar = enable_rar,
    };
    const exe = b.addExecutable(.{
        .name = "md-archive",
        .root_module = appModule(b, app_options),
    });
    b.installArtifact(exe);

    // Compiles without writing a binary, for `make watch`. Its own artifact: the installed one would
    // be linked and, under --watch -fincremental, not copied again (Zig 0.17.1).
    const check = b.addExecutable(.{ .name = "md-archive", .root_module = exe.root_module });
    b.step("check", "Check that md-archive compiles").dependOn(&check.step);

    // Unit tests
    const unit_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const run_unit_tests = b.addRunArtifact(unit_tests);
    const test_step = b.step("test", "Run Zig unit tests");
    test_step.dependOn(&run_unit_tests.step);
}
