const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const exe = b.addExecutable(.{
        .name = "md-launch",
        .root_module = launchModule(b, "src/main.zig", target, optimize),
    });
    b.installArtifact(exe);

    // Compiles without writing a binary, for `make watch`. Its own artifact: the installed one would
    // be linked and, under --watch -fincremental, not copied again (Zig 0.17.1).
    const check = b.addExecutable(.{ .name = "md-launch", .root_module = exe.root_module });
    b.step("check", "Check that md-launch compiles").dependOn(&check.step);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    const run_step = b.step("run", "Run md-launch");
    run_step.dependOn(&run_cmd.step);

    const unit_tests = b.addTest(.{
        .root_module = launchModule(b, "test.zig", target, optimize),
    });
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&b.addRunArtifact(unit_tests).step);
}

fn launchModule(b: *std.Build, root: []const u8, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    const module = b.createModule(.{
        .root_source_file = b.path(root),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .strip = optimize == .small or optimize == .fast,
    });
    const aerogel = b.dependency("aerogel", .{ .target = target, .optimize = optimize });
    module.addImport("aerogel", aerogel.module("aerogel"));

    // Vite builds the frontend (TSX + @aerogel/ui) into dist/; Zig stays pure and embeds those files.
    const dist_ui = [_][2][]const u8{
        .{ "launch_html", "dist/index.html" },
        .{ "launch_js", "dist/app.js" },
        .{ "launch_css", "dist/app.css" },
        .{ "launch_math_js", "dist/chunk-math.js" },
    };
    for (dist_ui) |file| module.addAnonymousImport(file[0], .{ .root_source_file = b.path(file[1]) });
    return module;
}
