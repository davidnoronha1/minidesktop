const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const production = b.option(bool, "production", "Package the UI into the binary") orelse true;
    const dev_ui_dir = b.option([]const u8, "dev-ui-dir", "Default UI directory to serve from disk in dev builds");

    const build_opts = b.addOptions();
    build_opts.addOption(bool, "production", production);
    build_opts.addOption(?[]const u8, "dev_ui_dir", dev_ui_dir);

    const exe = b.addExecutable(.{
        .name = "md-launch",
        .root_module = launchModule(b, "src/main.zig", target, optimize, build_opts),
    });

    const run_cmd = std.Build.Step.Run.create(b, "run md-launch");
    if (production) {
        // Package Vite's output after linking. UI-only changes reuse the native executable.
        const tools = b.dependency("aerogel", .{ .target = b.graph.host, .optimize = .ReleaseSmall });
        const pack = b.addRunArtifact(tools.artifact("aerogel-tool"));
        // Directory arguments don't track changes to individual chunks. Always repack.
        pack.has_side_effects = true;
        pack.addArgs(&.{ "package", "--aerogelBinary" });
        pack.addArtifactArg(exe);
        pack.addArg("--appDirectory");
        pack.addDirectoryArg(b.path("dist"));
        pack.addArg("--buildPackage");
        const bundled = pack.addOutputFileArg("md-launch");
        b.getInstallStep().dependOn(&b.addInstallBinFile(bundled, "md-launch").step);
        run_cmd.addFileArg(bundled);
    } else {
        b.installArtifact(exe);
        run_cmd.addArtifactArg(exe);
    }

    // Compiles without writing a binary, for `make watch`. Its own artifact: the installed one would
    // be linked and, under --watch -fincremental, not copied again (Zig 0.17.1).
    const check = b.addExecutable(.{ .name = "md-launch", .root_module = exe.root_module });
    b.step("check", "Check that md-launch compiles").dependOn(&check.step);

    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    const run_step = b.step("run", "Run md-launch");
    run_step.dependOn(&run_cmd.step);

    const unit_tests = b.addTest(.{
        .root_module = launchModule(b, "test.zig", target, optimize, build_opts),
    });
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&b.addRunArtifact(unit_tests).step);
}

fn launchModule(b: *std.Build, root: []const u8, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, build_opts: *std.Build.Step.Options) *std.Build.Module {
    const module = b.createModule(.{
        .root_source_file = b.path(root),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .strip = optimize == .small or optimize == .fast,
    });
    const aerogel = b.dependency("aerogel", .{ .target = target, .optimize = optimize });
    module.addImport("aerogel", aerogel.module("aerogel"));
    module.addOptions("build_options", build_opts);
    module.addImport("provider", b.createModule(.{
        .root_source_file = b.path("../chat/src/provider.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    }));

    return module;
}
