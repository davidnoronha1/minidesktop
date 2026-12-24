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

    // A module of its own, so it can't reach into the bar.
    const sysinfo = b.createModule(.{
        .root_source_file = b.path("src/sysinfo/sysinfo.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    sysinfo.addImport("aerogel", aerogel_dep.module("aerogel"));
    exe_module.addImport("sysinfo", sysinfo);

    const dbus_headers = b.addTranslateC(.{
        .root_source_file = b.path("src/tray/libdbus.h"),
        .target = target,
        .optimize = optimize,
    });
    dbus_headers.linkSystemLibrary("dbus-1", .{});
    const libdbus = dbus_headers.createModule();
    exe_module.addImport("libdbus", libdbus);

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

    const test_module = b.createModule(.{
        .root_source_file = b.path("src/tests.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });

    test_module.addImport("aerogel", aerogel_dep.module("aerogel"));
    test_module.addImport("sysinfo", sysinfo);
    test_module.addImport("libdbus", libdbus);
    addProxySchema(b, test_module);

    const unit_tests = b.addTest(.{
        .root_module = test_module,
    });
    const run_unit_tests = b.addRunArtifact(unit_tests);

    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_unit_tests.step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = sysinfo })).step);

    // On a bus of its own, so that it never meets the tray that is in use.
    const tray_module = b.createModule(.{
        .root_source_file = b.path("src/tray_e2e.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    tray_module.addImport("sysinfo", sysinfo);
    tray_module.addImport("libdbus", libdbus);
    const run_tray = b.addSystemCommand(&.{ "dbus-run-session", "--" });
    run_tray.addArtifactArg(b.addTest(.{ .name = "tray-e2e", .root_module = tray_module }));
    test_step.dependOn(&run_tray.step);
}

/// The types of md-layer-proxy's config file, which md-bar writes.
fn addProxySchema(b: *std.Build, module: *std.Build.Module) void {
    module.addAnonymousImport("proxy_schema", .{ .root_source_file = b.path("../wlproxy/src/schema.zig") });
}

/// Vite builds the frontend (TSX + @aerogel/ui + signals) into dist/; Zig stays pure and embeds those files.
fn addSharedUi(b: *std.Build, module: *std.Build.Module) void {
    const files = [_][2][]const u8{
        .{ "bar_html", "dist/index.html" },
        .{ "bar_js", "dist/app.js" },
        .{ "bar_css", "dist/app.css" },
    };
    for (files) |file| {
        module.addAnonymousImport(file[0], .{ .root_source_file = b.path(file[1]) });
    }
}
