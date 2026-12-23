//! Prints what sysinfo reports, one JSON object per line: `zig build sysinfo -- power activity`
//! also watches those topics. For looking at sources without a bar.

const std = @import("std");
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
    var system = sysinfo.System.start(init.gpa, init.io, .{ .ctx = &printer, .on_event = Printer.onEvent });
    defer system.stop();
    system.watch(topics);

    // Until stdin closes, or a line is entered.
    var byte: [1]u8 = undefined;
    _ = std.c.read(0, &byte, 1);
    return 0;
}
