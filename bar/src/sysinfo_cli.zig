//! Prints what sysinfo reports, one JSON object per line: `zig build sysinfo -- power activity`
//! also watches those topics. Each line of input is a command, like `{"brightness":50}`, and the
//! end of input stops it. For trying sources without a bar.

const std = @import("std");
const aerogel = @import("aerogel");
const sysinfo = @import("sysinfo");

const Printer = struct {
    allocator: std.mem.Allocator,

    fn onEvent(ctx: ?*anyopaque, event: sysinfo.Event) void {
        const self: *Printer = @ptrCast(@alignCast(ctx.?));
        const line = std.fmt.allocPrint(self.allocator, "{f}\n", .{std.json.fmt(event, .{})}) catch return;
        defer self.allocator.free(line);
        // One write per line, so lines from different threads don't mix.
        _ = std.c.write(1, line.ptr, line.len);
    }
};

pub fn main(init: std.process.Init) !u8 {
    var topics: sysinfo.Topics = .empty;
    var args = init.minimal.args.iterate();
    _ = args.next();
    while (args.next()) |arg| topics.insert(std.meta.stringToEnum(sysinfo.Topic, arg) orelse {
        std.debug.print("unknown topic: {s}\n", .{arg});
        return 2;
    });

    var printer: Printer = .{ .allocator = init.gpa };
    var loop: aerogel.Tasks = try .init(init.gpa, init.io);
    defer loop.deinit();
    var system = sysinfo.System.start(init.gpa, init.io, &loop, .{ .ctx = &printer, .on_event = Printer.onEvent });
    defer system.stop();
    system.watch(topics);
    try loop.start();
    // Before `system.stop`, which needs the loop to be still.
    defer loop.stop();

    var buffer: [4096]u8 = undefined;
    var stdin = std.Io.File.stdin().reader(init.io, &buffer);
    while (try stdin.interface.takeDelimiter('\n')) |line| {
        const command = std.json.parseFromSlice(sysinfo.Command, init.gpa, line, .{}) catch |err| {
            std.debug.print("not a command: {t}\n", .{err});
            continue;
        };
        defer command.deinit();
        system.run(command.value) catch |err| std.debug.print("failed: {t}\n", .{err});
    }
    return 0;
}
