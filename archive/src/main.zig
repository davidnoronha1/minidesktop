const std = @import("std");
const cli = @import("cli.zig");
const zutil = @import("zutil.zig");

const c = @import("c");

const Command = struct {
    names: []const []const u8,
    run: *const fn (std.mem.Allocator, []const []const u8) anyerror!u8,
};

const commands = [_]Command{
    .{ .names = &.{"open"}, .run = @import("cmd/open.zig").run },
    .{ .names = &.{"mount"}, .run = @import("cmd/mount.zig").run },
    .{ .names = &.{ "umount", "unmount" }, .run = @import("cmd/umount.zig").run },
    .{ .names = &.{ "list", "ls" }, .run = @import("cmd/list.zig").run },
    .{ .names = &.{ "extract", "x" }, .run = @import("cmd/extract.zig").run },
    .{ .names = &.{ "create", "c" }, .run = @import("cmd/create.zig").run },
    .{ .names = &.{"formats"}, .run = formats },
    .{ .names = &.{ "--version", "version" }, .run = version },
    .{ .names = &.{ "--help", "-h", "help" }, .run = help },
};

fn usage() void {
    const text =
        \\md-archive - mount and extract archives (7-Zip backend, FUSE mount)
        \\
        \\Usage:
        \\  md-archive open <archive>...
        \\  md-archive mount [--foreground] [--idle-timeout SEC] <archive>
        \\  md-archive umount <archive-or-mountpoint>...
        \\  md-archive list <archive>
        \\  md-archive extract [--here|--to [DIR]] [--folder DIR] <archive>...
        \\  md-archive create [--folder DIR] [--] <files...>
        \\
        \\Options:
        \\  --help, -h       Show this help
        \\  --version        Show version
        \\
    ;
    cli.stderrPrint(text, .{});
}

fn help(_: std.mem.Allocator, _: []const []const u8) !u8 {
    usage();
    return 0;
}

fn version(_: std.mem.Allocator, _: []const []const u8) !u8 {
    cli.stdoutPrint("md-archive 0.1.0 (7-Zip 26.06 backend)\n", .{});
    return 0;
}

fn formats(_: std.mem.Allocator, _: []const []const u8) !u8 {
    if (c.md7z_init() != c.MD7Z_OK) return error.OpenFailed;
    var i: u32 = 0;
    while (i < c.md7z_format_count()) : (i += 1) {
        cli.stdoutPrint("{s}: {s}\n", .{ c.md7z_format_name(i), c.md7z_format_exts(i) });
    }
    return 0;
}

fn runCommand(name: []const u8, args: []const []const u8) u8 {
    for (commands) |cmd| {
        for (cmd.names) |n| if (std.mem.eql(u8, n, name)) {
            return cmd.run(std.heap.c_allocator, args) catch |e| {
                cli.stderrPrint("md-archive {s}: {s}\n", .{ cmd.names[0], @errorName(e) });
                return 1;
            };
        };
    }
    cli.stderrPrint("md-archive: unknown command '{s}'\n", .{name});
    usage();
    return 2;
}

pub fn main(init: std.process.Init) !void {
    zutil.io = init.io;
    _ = c.signal(c.SIGPIPE, c.SIG_IGN);

    const argv = try init.minimal.args.toSlice(init.arena.allocator());
    if (argv.len < 2) {
        usage();
        std.process.exit(2);
    }
    std.process.exit(runCommand(argv[1], argv[2..]));
}

test {
    _ = @import("safety.zig");
    _ = @import("volume.zig");
}
