const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const production = b.option(bool, "production", "Package the UI into the binary") orelse true;
    const dev_ui_dir = b.option([]const u8, "dev-ui-dir", "Default UI directory to serve from disk in dev builds");

    const build_opts = b.addOptions();
    build_opts.addOption(bool, "production", production);
    build_opts.addOption(?[]const u8, "dev_ui_dir", dev_ui_dir);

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
    exe_module.addOptions("build_options", build_opts);

    const shared = b.dependency("md_shared", .{ .target = target, .optimize = optimize });
    const sysinfo = shared.module("sysinfo");
    inline for (.{ "sysinfo", "tray", "niri" }) |name| exe_module.addImport(name, shared.module(name));

    const exe = b.addExecutable(.{
        .name = "md-bar",
        .root_module = exe_module,
    });

    const run_cmd = b.addRunArtifact(exe);
    if (production) {
        // Package the UI output after linking. UI-only changes reuse the native executable.
        const tools = b.dependency("aerogel", .{ .target = b.graph.host, .optimize = .Debug });
        const pack = b.addRunArtifact(tools.artifact("aerogel-tool"));
        // Directory arguments don't track changes to individual files. Always repack.
        pack.has_side_effects = true;
        pack.addArgs(&.{ "package", "--aerogelBinary" });
        pack.addArtifactArg(exe);
        pack.addArg("--appDirectory");
        pack.addDirectoryArg(b.path("dist"));
        pack.addArg("--buildPackage");
        const bundled = pack.addOutputFileArg("md-bar");
        b.getInstallStep().dependOn(&b.addInstallBinFile(bundled, "md-bar").step);
        run_cmd.addFileArg(bundled);
    } else {
        b.installArtifact(exe);
        run_cmd.addArtifactArg(exe);
    }

    // Compiles without writing a binary, for `make watch`. Its own artifact: the installed one would
    // be linked and, under --watch -fincremental, not copied again (Zig 0.17.1).
    const check = b.addExecutable(.{ .name = "md-bar", .root_module = exe_module });
    b.step("check", "Check that md-bar compiles").dependOn(&check.step);

    run_cmd.step.dependOn(b.getInstallStep());
    const run_step = b.step("run", "Run md-bar");
    run_step.dependOn(&run_cmd.step);

    const cli_module = b.createModule(.{
        .root_source_file = b.path("src/sysinfo_cli.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    cli_module.addImport("aerogel", aerogel_dep.module("aerogel"));
    cli_module.addImport("sysinfo", sysinfo);
    const run_cli = b.addRunArtifact(b.addExecutable(.{ .name = "sysinfo", .root_module = cli_module }));
    run_cli.addPassthruArgs();
    const cli_step = b.step("sysinfo", "Print system events as JSON (topics to watch as arguments)");
    cli_step.dependOn(&run_cli.step);

    const TestSuite = enum { bar, sysinfo, tray, bluetooth };
    const test_step = b.step("test", "Run unit and D-Bus integration tests");
    for ([_]TestSuite{ .bar, .sysinfo, .tray, .bluetooth }) |suite| {
        const module = b.createModule(.{
            .root_source_file = b.path(if (suite == .sysinfo) "test_sysinfo.zig" else "test.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        });
        module.addImport("aerogel", aerogel_dep.module("aerogel"));
        module.addImport("md-shared", shared.module("md-shared"));
        inline for (.{ "dbus", "sysinfo", "tray", "niri" }) |name| module.addImport(name, shared.module(name));
        if (suite != .sysinfo) {
            const options = b.addOptions();
            options.addOption(TestSuite, "suite", suite);
            module.addOptions("test_options", options);
        }
        const tests = b.addTest(.{
            .name = b.fmt("{s}-tests", .{@tagName(suite)}),
            .root_module = module,
        });

        switch (suite) {
            .bar, .sysinfo => test_step.dependOn(&b.addRunArtifact(tests).step),
            .tray, .bluetooth => {
                // Keep each integration test away from the real tray and BlueZ.
                const run = b.addSystemCommand(&.{
                    "dbus-run-session", "--", "sh", "-c", "DBUS_SYSTEM_BUS_ADDRESS=$DBUS_SESSION_BUS_ADDRESS exec \"$0\"",
                });
                run.addArtifactArg(tests);
                test_step.dependOn(&run.step);
            },
        }
    }
}
