const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const production = b.option(bool, "production", "Embed the UI into the binary") orelse true;
    const dev_ui_dir = b.option([]const u8, "dev-ui-dir", "Default UI directory to serve from disk in dev builds");

    const build_opts = b.addOptions();
    build_opts.addOption(bool, "production", production);
    build_opts.addOption(?[]const u8, "dev_ui_dir", dev_ui_dir);

    const exe = b.addExecutable(.{
        .name = "md-dialog",
        .root_module = dialogModule(b, "src/main.zig", target, optimize, production, build_opts),
    });
    b.installArtifact(exe);

    // Compiles without writing a binary, for `make watch`. Its own artifact: the installed one would
    // be linked and, under --watch -fincremental, not copied again (Zig 0.17.1).
    const check = b.addExecutable(.{ .name = "md-dialog", .root_module = exe.root_module });
    b.step("check", "Check that md-dialog compiles").dependOn(&check.step);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    const run_step = b.step("run", "Run md-dialog");
    run_step.dependOn(&run_cmd.step);

    const unit_tests = b.addTest(.{
        .root_module = dialogModule(b, "test.zig", target, optimize, production, build_opts),
    });
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&b.addRunArtifact(unit_tests).step);
}

fn dialogModule(b: *std.Build, root: []const u8, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, production: bool, build_opts: *std.Build.Step.Options) *std.Build.Module {
    const module = b.createModule(.{
        .root_source_file = b.path(root),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .strip = optimize == .small or optimize == .fast,
    });
    const aerogel = b.dependency("aerogel", .{ .target = target, .optimize = optimize });
    module.addImport("aerogel", aerogel.module("aerogel"));
    const shared = b.dependency("md_shared", .{ .target = target, .optimize = optimize });
    module.addImport("md-shared", shared.module("md-shared"));
    module.addOptions("build_options", build_opts);

    // The UI build writes the frontend (TSX + @aerogel/ui) into dist/; production embeds those 3 files.
    if (production) {
        const dist_ui = [_][2][]const u8{
            .{ "dialog_html", "dist/index.html" },
            .{ "dialog_js", "dist/app.js" },
            .{ "dialog_css", "dist/app.css" },
        };
        for (dist_ui) |file| module.addAnonymousImport(file[0], .{ .root_source_file = b.path(file[1]) });
    }
    return module;
}
