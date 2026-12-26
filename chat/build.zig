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
        .name = "md-chat",
        .root_module = chatModule(b, "src/main.zig", target, optimize, production, build_opts),
    });
    b.installArtifact(exe);

    const check = b.addExecutable(.{ .name = "md-chat", .root_module = exe.root_module });
    b.step("check", "Check that md-chat compiles").dependOn(&check.step);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    b.step("run", "Run md-chat").dependOn(&run_cmd.step);

    const unit_tests = b.addTest(.{
        .root_module = chatModule(b, "test.zig", target, optimize, production, build_opts),
    });
    b.step("test", "Run unit tests").dependOn(&b.addRunArtifact(unit_tests).step);
}

fn chatModule(b: *std.Build, root: []const u8, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, production: bool, build_opts: *std.Build.Step.Options) *std.Build.Module {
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

    if (production) {
        const dist_ui = [_][2][]const u8{
            .{ "chat_html", "dist/index.html" },
            .{ "chat_js", "dist/app.js" },
            .{ "chat_css", "dist/app.css" },
        };
        for (dist_ui) |file| module.addAnonymousImport(file[0], .{ .root_source_file = b.path(file[1]) });
    }
    return module;
}
