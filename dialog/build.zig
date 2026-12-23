const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const exe = b.addExecutable(.{
        .name = "md-dialog",
        .root_module = dialogModule(b, "src/main.zig", target, optimize),
    });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    const run_step = b.step("run", "Run md-dialog");
    run_step.dependOn(&run_cmd.step);

    const unit_tests = b.addTest(.{
        .root_module = dialogModule(b, "src/tests.zig", target, optimize),
    });
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&b.addRunArtifact(unit_tests).step);
}

fn dialogModule(b: *std.Build, root: []const u8, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    const module = b.createModule(.{
        .root_source_file = b.path(root),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .strip = optimize == .small or optimize == .fast,
    });
    const aerogel = b.dependency("aerogel", .{ .target = target, .optimize = optimize });
    module.addImport("aerogel", aerogel.module("aerogel"));

    // The shared web components live outside this package, so each file is an import that
    // dialog.zig embeds by name.
    const shared_ui = [_][2][]const u8{
        .{ "ui_index", "../ui/index.js" },
        .{ "ui_css", "../ui/ui.css" },
        .{ "ui_preact", "../ui/vendor/preact.mjs" },
        .{ "ui_hooks", "../ui/vendor/hooks.mjs" },
        .{ "ui_htm", "../ui/vendor/htm.mjs" },
    };
    for (shared_ui) |file| module.addAnonymousImport(file[0], .{ .root_source_file = b.path(file[1]) });
    return module;
}
