const std = @import("std");
const builtin = @import("builtin");
const build_options = @import("build_options");
const spec = @import("spec.zig");
const core = @import("core.zig");
const frontend = @import("frontend.zig");

const gtk_frontend = if (build_options.have_gtk and builtin.os.tag == .linux)
    @import("gtk_frontend.zig")
else
    @import("gtk_stub.zig");
const web_frontend = if (build_options.have_web)
    @import("web_frontend.zig")
else
    @import("web_stub.zig");

fn writeAll(fd: c_int, data: []const u8) void {
    var written: usize = 0;
    while (written < data.len) {
        const n = std.c.write(fd, data.ptr + written, data.len - written);
        if (n > 0) {
            written += @intCast(n);
        } else if (n < 0 and std.c.errno(n) == .INTR) {
            continue;
        } else {
            break;
        }
    }
}

fn writeError(msg: []const u8) void {
    writeAll(2, "md-dialog: ");
    writeAll(2, msg);
    writeAll(2, "\n");
}

fn resolveFrontendChoice(dialog_spec: *const spec.DialogSpec, environ_map: *const std.process.Environ.Map) spec.FrontendChoice {
    if (dialog_spec.frontend != .auto) return dialog_spec.frontend;
    if (environ_map.get("MD_DIALOG_FRONTEND")) |v| {
        if (spec.parseFrontendChoice(v)) |c| return c;
    }
    return .auto;
}

fn selectFrontend(dialog_spec: *const spec.DialogSpec, environ_map: *const std.process.Environ.Map) ?frontend.Frontend {
    const choice = resolveFrontendChoice(dialog_spec, environ_map);
    switch (choice) {
        .gtk => {
            if (build_options.have_gtk) return gtk_frontend.asFrontend();
            return null;
        },
        .web => {
            if (build_options.have_web) return web_frontend.asFrontend();
            return null;
        },
        .auto => {
            if (comptime build_options.have_gtk) {
                if (builtin.os.tag == .linux and gtk_frontend.isAvailable(environ_map)) {
                    return gtk_frontend.asFrontend();
                }
            }
            if (comptime build_options.have_web) return web_frontend.asFrontend();
            if (comptime build_options.have_gtk) return gtk_frontend.asFrontend();
            return null;
        },
    }
}

pub fn main(init: std.process.Init) u8 {
    const arena = init.arena.allocator();
    const all_args = init.minimal.args.toSlice(arena) catch {
        writeError("failed to read command-line arguments");
        return @intFromEnum(spec.ExitCode.err);
    };
    const args = if (all_args.len > 0) all_args[1..] else all_args;

    const parsed = spec.parseArgs(arena, args) catch {
        writeError("out of memory while parsing arguments");
        return @intFromEnum(spec.ExitCode.err);
    };

    const dialog_spec = switch (parsed) {
        .help => {
            writeAll(1, spec.usage_text);
            return @intFromEnum(spec.ExitCode.ok);
        },
        .err => |msg| {
            writeError(msg);
            return @intFromEnum(spec.ExitCode.err);
        },
        .spec => |s| s,
    };

    const env_map = init.environ_map;

    const fe = selectFrontend(&dialog_spec, env_map) orelse {
        const choice = resolveFrontendChoice(&dialog_spec, env_map);
        const name = switch (choice) {
            .gtk => "gtk",
            .web => "web",
            .auto => "auto",
        };
        writeError("no frontend available for selection: ");
        writeAll(2, name);
        writeAll(2, "\n");
        return @intFromEnum(spec.ExitCode.err);
    };

    var result = core.run(init.gpa, &dialog_spec, fe, .{
        .runtime = .{ .io = init.io, .environ_map = env_map },
    });
    defer result.deinit(init.gpa);

    if (result.output) |out| {
        writeAll(1, out);
    }
    if (result.error_message) |msg| {
        writeError(msg);
    }
    return @intFromEnum(result.exit_code);
}
