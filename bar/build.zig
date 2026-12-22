const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const exe_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .strip = optimize == .small or optimize == .fast,
    });

    const aerogel_dep = b.dependency("aerogel", .{
        .target = target,
        .optimize = optimize,
    });
    exe_module.addImport("aerogel", aerogel_dep.module("aerogel"));
    addSharedUi(b, exe_module);
    addProxySchema(b, exe_module);

    const exe = b.addExecutable(.{
        .name = "md-bar",
        .root_module = exe_module,
    });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    const run_step = b.step("run", "Run md-bar");
    run_step.dependOn(&run_cmd.step);

    const test_module = b.createModule(.{
        .root_source_file = b.path("src/tests.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });

    test_module.addImport("aerogel", aerogel_dep.module("aerogel"));
    addProxySchema(b, test_module);

    const unit_tests = b.addTest(.{
        .root_module = test_module,
    });
    const run_unit_tests = b.addRunArtifact(unit_tests);

    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_unit_tests.step);
}

/// The types of md-layer-proxy's config file, which md-bar writes.
fn addProxySchema(b: *std.Build, module: *std.Build.Module) void {
    module.addAnonymousImport("proxy_schema", .{ .root_source_file = b.path("../wlproxy/src/schema.zig") });
}

/// Shared web UI files live outside this package; embed them by import name.
fn addSharedUi(b: *std.Build, module: *std.Build.Module) void {
    const files = [_][2][]const u8{
        .{ "ui_index", "../ui/index.js" },
        .{ "ui_signals", "../ui/signals.js" },
        .{ "ui_css", "../ui/ui.css" },
        .{ "ui_preact", "../ui/vendor/preact.mjs" },
        .{ "ui_hooks", "../ui/vendor/hooks.mjs" },
        .{ "ui_htm", "../ui/vendor/htm.mjs" },
        .{ "ui_signals_mjs", "../ui/vendor/signals.mjs" },
        .{ "ui_signals_core_mjs", "../ui/vendor/signals-core.mjs" },
    };
    for (files) |file| {
        module.addAnonymousImport(file[0], .{ .root_source_file = b.path(file[1]) });
    }
}
