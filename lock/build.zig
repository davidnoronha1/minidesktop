const std = @import("std");

// Void installations can have the runtime SONAMEs without development symlinks.
fn library(b: *std.Build, name: []const u8) std.Build.LazyPath {
    const output = b.run(&.{ "cc", b.fmt("-print-file-name={s}", .{name}) });
    return .{ .cwd_relative = std.mem.trim(u8, output, " \r\n") };
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const aerogel = b.dependency("aerogel", .{ .target = target, .optimize = optimize });
    const cairo = library(b, "libcairo.so.2");
    const freetype = library(b, "libfreetype.so.6");
    const xkb = library(b, "libxkbcommon.so.0");
    const pam = library(b, "libpam.so.0");

    const tests = b.addSystemCommand(&.{ "python3", "test.py" });
    tests.has_side_effects = true;
    inline for (.{ "md-lock", "mock-lock", "preview" }) |name| {
        const preview = comptime std.mem.eql(u8, name, "preview");
        const mock = comptime std.mem.eql(u8, name, "mock-lock");
        const module = b.createModule(.{
            .root_source_file = b.path(if (preview) "preview.zig" else "main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        });
        module.addObjectFile(cairo);
        module.addObjectFile(freetype);
        const exe = b.addExecutable(.{ .name = name, .root_module = module });
        if (preview) {
            const render = b.addRunArtifact(exe);
            render.has_side_effects = true;
            b.step("preview", "Render samples without locking").dependOn(&render.step);
            continue;
        }
        module.addImport("wayland", aerogel.module("wayland"));
        module.addObjectFile(xkb);
        if (mock) {
            module.addCSourceFile(.{ .file = b.path("tests/pam.c") });
            tests.addArtifactArg(exe);
        } else {
            module.addObjectFile(pam);
            b.installArtifact(exe);
            tests.addArtifactArg(exe);
        }
    }
    const auth_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("auth.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    }) });
    const suite = b.step("test", "Run authentication and private compositor tests");
    suite.dependOn(&b.addRunArtifact(auth_tests).step);
    suite.dependOn(&tests.step);
}
