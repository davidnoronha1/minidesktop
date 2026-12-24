const std = @import("std");
const tailscale = @import("../src/sysinfo/tailscale.zig");
const parse = tailscale.parse;
const Watcher = tailscale.Watcher;

const example =
    \\{"Version":"1","BackendState":"Running","Self":{"HostName":"Laptop","DNSName":"laptop.example.ts.net.","OS":"linux","TailscaleIPs":["100.64.0.1","fd7a::1"],"Online":true},
    \\ "CurrentTailnet":{"Name":"me@example.com","MagicDNSSuffix":"example.ts.net"},
    \\ "Peer":{"a":{"HostName":"server","DNSName":"","OS":"linux","TailscaleIPs":["100.64.0.3"],"Online":true,"ExitNode":true},
    \\         "b":{"HostName":"localhost","DNSName":"phone.example.ts.net.","OS":"android","TailscaleIPs":null,"Online":true},
    \\         "c":{"HostName":"old","DNSName":"old.example.ts.net.","OS":"linux","TailscaleIPs":["100.64.0.4"],"Online":false}}}
;

test "parse lists the connected devices by name" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const state = try parse(arena.allocator(), example);
    try std.testing.expect(state.connected);
    try std.testing.expectEqualStrings("laptop", state.name.?);
    try std.testing.expectEqualStrings("100.64.0.1", state.address.?);
    try std.testing.expectEqual(1, state.offline);
    try std.testing.expectEqual(2, state.devices.len);
    try std.testing.expectEqualStrings("phone", state.devices[0].name);
    try std.testing.expectEqual(null, state.devices[0].address);
    try std.testing.expectEqualStrings("server", state.devices[1].name);
    try std.testing.expect(state.devices[1].exit_node);

    const stopped = try parse(arena.allocator(), "{\"BackendState\":\"Stopped\",\"Peer\":null}");
    try std.testing.expect(!stopped.connected and stopped.devices.len == 0);
}

/// Stands in for tailscaled.
const Service = struct {
    server: std.Io.net.Server,
    subscriber: ?std.Io.net.Stream = null,

    fn start(path: []const u8) !Service {
        const address: std.Io.net.UnixAddress = try .init(path);
        return .{ .server = try address.listen(std.testing.io, .{}) };
    }

    fn stop(self: *Service) void {
        if (self.subscriber) |s| s.close(std.testing.io);
        self.server.deinit(std.testing.io);
    }

    fn say(stream: std.Io.net.Stream, text: []const u8) !void {
        var writer = stream.writer(std.testing.io, &.{});
        try writer.interface.writeAll(text);
    }

    /// Answer requests until `count` statuses have been asked for.
    fn serve(self: *Service, count: usize, body: []const u8) !void {
        const io = std.testing.io;
        var left = count;
        while (left > 0) {
            const stream = try self.server.accept(io);
            var buf: [512]u8 = undefined;
            var reader = stream.reader(io, &buf);
            const line = try reader.interface.takeDelimiterInclusive('\n');
            const subscribe = std.mem.indexOf(u8, line, "watch-ipn-bus") != null;
            while ((try reader.interface.takeDelimiterInclusive('\n')).len > 2) {}
            try say(stream, "HTTP/1.0 200 OK\r\nContent-Type: application/json\r\n\r\n");
            if (subscribe) {
                self.subscriber = stream;
                continue;
            }
            try say(stream, body);
            stream.close(io);
            left -= 1;
        }
    }
};

test "the watcher follows the service as it starts, changes and stops" {
    const aerogel = @import("aerogel");
    const io = std.testing.io;
    const Seen = struct {
        mutex: std.Io.Mutex = .init,
        /// 'n'ull, 'o'ff, 'c'onnected.
        last: u8 = '?',

        fn onEvent(ctx: ?*anyopaque, event: @import("../src/sysinfo/sysinfo.zig").Event) void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            const state = event.tailscale;
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);
            self.last = if (state) |s| (if (s.connected) 'c' else 'o') else 'n';
        }

        fn expect(self: *@This(), wanted: u8) !void {
            for (0..300) |_| {
                {
                    self.mutex.lockUncancelable(io);
                    defer self.mutex.unlock(io);
                    if (self.last == wanted) return;
                }
                try std.Io.sleep(io, .fromMilliseconds(10), .awake);
            }
            std.debug.print("waited for '{c}', have '{c}'\n", .{ wanted, self.last });
            return error.Timeout;
        }
    };

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&buf, ".zig-cache/tmp/{s}/s", .{tmp.sub_path}, 0);

    var seen: Seen = .{};
    var loop: aerogel.Tasks = try .init(std.testing.allocator, io);
    defer loop.deinit();
    var watcher: Watcher = .{
        .allocator = std.testing.allocator,
        .io = io,
        .listener = .{ .ctx = &seen, .on_event = Seen.onEvent },
        .socket = path,
    };
    defer watcher.deinit();
    defer loop.remove(&watcher);
    try loop.add(.init(&watcher));
    try loop.start();
    try seen.expect('n');

    var service: Service = try .start(path);
    // Once on connecting, and once for the subscription's first answer.
    try service.serve(2, example);
    try seen.expect('c');
    try Service.say(service.subscriber.?, "{\"State\":4}\n");
    try service.serve(1, "{\"BackendState\":\"Stopped\"}");
    try seen.expect('o');
    try Service.say(service.subscriber.?, "{\"State\":6}\n");
    try service.serve(1, example);
    try seen.expect('c');

    service.stop();
    try seen.expect('o');
    try tmp.dir.deleteFile(io, "s");
    service = try .start(path);
    defer service.stop();
    try service.serve(2, example);
    try seen.expect('c');
}
