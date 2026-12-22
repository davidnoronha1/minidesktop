const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const opt_gtk = b.option(bool, "gtk", "Include GTK3 frontend (default true)") orelse true;
    const opt_web = b.option(bool, "web", "Include web (aerogel/Chromium) frontend (default false)") orelse false;

    const have_gtk = opt_gtk and target.result.os.tag == .linux;
    const have_web = opt_web;

    const options = b.addOptions();
    options.addOption(bool, "have_gtk", have_gtk);
    options.addOption(bool, "have_web", have_web);

    const exe_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .strip = optimize == .small or optimize == .fast,
    });
    exe_module.addOptions("build_options", options);
    if (have_web) {
        const aerogel_dep = b.dependency("aerogel", .{
            .target = target,
            .optimize = optimize,
        });
        exe_module.addImport("aerogel", aerogel_dep.module("aerogel"));
    }

    const exe = b.addExecutable(.{
        .name = "md-dialog",
        .root_module = exe_module,
    });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    const run_step = b.step("run", "Run md-dialog");
    run_step.dependOn(&run_cmd.step);

    const test_options = b.addOptions();
    test_options.addOption(bool, "have_gtk", false);
    test_options.addOption(bool, "have_web", have_web);

    const test_module = b.createModule(.{
        .root_source_file = b.path("src/tests.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    test_module.addOptions("build_options", test_options);
    const unit_tests = b.addTest(.{
        .root_module = test_module,
    });
    const run_unit_tests = b.addRunArtifact(unit_tests);

    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_unit_tests.step);
}
