const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const production = b.option(bool, "production", "Embed the UI into the binary") orelse true;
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
    if (production) addUi(b, exe_module);

    const dbus_headers = b.addTranslateC(.{
        .root_source_file = b.path("src/dbus/libdbus.h"),
        .target = target,
        .optimize = optimize,
    });
    dbus_headers.linkSystemLibrary("dbus-1", .{});
    const dbus = b.createModule(.{
        .root_source_file = b.path("src/dbus/dbus.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    dbus.addImport("libdbus", dbus_headers.createModule());
    exe_module.addImport("dbus", dbus);

    // A module of its own, so it can't reach into the bar.
    const sysinfo = b.createModule(.{
        .root_source_file = b.path("src/sysinfo/sysinfo.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    sysinfo.addImport("aerogel", aerogel_dep.module("aerogel"));
    sysinfo.addImport("dbus", dbus);
    exe_module.addImport("sysinfo", sysinfo);

    const exe = b.addExecutable(.{
        .name = "md-bar",
        .root_module = exe_module,
    });
    b.installArtifact(exe);

    // Compiles without writing a binary, for `make watch`. Its own artifact: the installed one would
    // be linked and, under --watch -fincremental, not copied again (Zig 0.17.1).
    const check = b.addExecutable(.{ .name = "md-bar", .root_module = exe_module });
    b.step("check", "Check that md-bar compiles").dependOn(&check.step);

    const run_cmd = b.addRunArtifact(exe);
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
        // The sysinfo suite imports individual implementation files by path.
        if (suite != .sysinfo) module.addImport("sysinfo", sysinfo);
        module.addImport("dbus", dbus);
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

/// Vite builds the page into dist/, which main.zig embeds.
fn addUi(b: *std.Build, module: *std.Build.Module) void {
    for ([_][]const u8{ "index.html", "app.js", "app.css" }) |name| {
        module.addAnonymousImport(name, .{ .root_source_file = b.path(b.fmt("dist/{s}", .{name})) });
    }
}
