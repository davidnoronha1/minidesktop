const std = @import("std");
const chat = @import("chat.zig");

const usage =
    \\usage: md-chat [--prompt <text>] [--handoff <file>] [--ui <dir>]
    \\
;

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    var opts: chat.Options = .{};

    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
            try std.Io.File.stdout().writeStreamingAll(init.io, usage);
            return 0;
        } else if (std.mem.eql(u8, arg, "--prompt")) {
            i += 1;
            if (i >= args.len) {
                std.debug.print("md-chat: missing value for --prompt\n", .{});
                return 2;
            }
            opts.prompt = args[i];
        } else if (std.mem.eql(u8, arg, "--handoff")) {
            i += 1;
            if (i >= args.len) {
                std.debug.print("md-chat: missing value for --handoff\n", .{});
                return 2;
            }
            opts.handoff_path = args[i];
        } else if (std.mem.eql(u8, arg, "--ui")) {
            i += 1;
            if (i >= args.len) {
                std.debug.print("md-chat: missing value for --ui\n", .{});
                return 2;
            }
            opts.ui_dir = args[i];
        } else {
            std.debug.print("md-chat: unknown argument: {s}\n", .{arg});
            return 2;
        }
    }

    return chat.run(init, opts);
}
