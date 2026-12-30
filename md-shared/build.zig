const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const aerogel_mod = b.dependency("aerogel", .{ .target = target, .optimize = optimize }).module("aerogel");

    const shared = b.addModule("md-shared", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    shared.addImport("aerogel", aerogel_mod);

    // D-Bus translation and linkage are lazy until a consumer selects tray or sysinfo.
    const dbus_headers = b.addTranslateC(.{
        .root_source_file = b.path("src/dbus/libdbus.h"),
        .target = target,
        .optimize = optimize,
    });
    dbus_headers.linkSystemLibrary("dbus-1", .{});
    const dbus = b.addModule("dbus", .{
        .root_source_file = b.path("src/dbus/dbus.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    dbus.addImport("libdbus", dbus_headers.createModule());

    const sysinfo = b.addModule("sysinfo", .{
        .root_source_file = b.path("src/sysinfo/sysinfo.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    sysinfo.addImport("aerogel", aerogel_mod);
    sysinfo.addImport("dbus", dbus);
    inline for (.{ "tray", "niri" }, .{ "tray/tray.zig", "niri/niri.zig" }) |name, src| {
        const mod = b.addModule(name, .{
            .root_source_file = b.path("src/" ++ src),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        });
        mod.addImport("aerogel", aerogel_mod);
        if (comptime std.mem.eql(u8, name, "tray")) {
            mod.addImport("dbus", dbus);
        } else {
            shared.addImport(name, mod);
        }
    }

    const tests = b.addTest(.{ .root_module = shared });
    b.step("test", "Run shared capability tests").dependOn(&b.addRunArtifact(tests).step);
}
