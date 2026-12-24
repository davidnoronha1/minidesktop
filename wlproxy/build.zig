const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = .small });

    if (target.result.os.tag != .linux) {
        @panic("md-layer-proxy is Linux-only");
    }

    const recording = b.createModule(.{
        .root_source_file = b.path("tools/recording.zig"),
        .target = target,
        .optimize = optimize,
    });
    const exe_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = false,
        .strip = optimize == .small or optimize == .fast,
    });
    exe_module.addImport("recording", recording);

    const exe = b.addExecutable(.{
        .name = "md-layer-proxy",
        .root_module = exe_module,
    });
    b.installArtifact(exe);

    // Compiles without writing a binary, for `make watch`. Its own artifact: the installed one would
    // be linked and, under --watch -fincremental, not copied again (Zig 0.17.1).
    const check = b.addExecutable(.{ .name = "md-layer-proxy", .root_module = exe.root_module });
    b.step("check", "Check that md-layer-proxy compiles").dependOn(&check.step);

    const test_module = b.createModule(.{
        .root_source_file = b.path("test.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = false,
    });
    test_module.addImport("recording", recording);
    test_module.addAnonymousImport("fixture_c2s", .{
        .root_source_file = b.path("testdata/chromium-c2s.bin"),
    });
    test_module.addAnonymousImport("fixture_s2c", .{
        .root_source_file = b.path("testdata/chromium-s2c.bin"),
    });
    const unit_tests = b.addTest(.{
        .root_module = test_module,
    });
    const run_unit_tests = b.addRunArtifact(unit_tests);

    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_unit_tests.step);
}
