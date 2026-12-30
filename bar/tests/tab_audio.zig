const std = @import("std");
const TabAudio = @import("../src/tab_audio.zig").TabAudio;

/// Stands in for the aerogel daemon: answers one request.
const Daemon = struct {
    server: std.Io.net.Server,
    reply: []const u8,
    request: [512]u8 = undefined,
    len: usize = 0,

    fn serve(self: *Daemon) void {
        self.answer() catch {};
    }

    fn answer(self: *Daemon) !void {
        const io = std.testing.io;
        const stream = try self.server.accept(io);
        defer stream.close(io);
        var buf: [512]u8 = undefined;
        var reader = stream.reader(io, &buf);
        const line = try reader.interface.takeDelimiterInclusive('\n');
        @memcpy(self.request[0..line.len], line);
        self.len = line.len;
        var writer = stream.writer(io, &.{});
        try writer.interface.writeAll(self.reply);
    }
};

/// What the page gets for `command`, and what the daemon was asked.
fn ask(arena: std.mem.Allocator, command: TabAudio.Command, reply: []const u8) ![2][]const u8 {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDir(io, "aerogel", .fromMode(0o700));
    const dir = try tmp.dir.realPathFileAlloc(io, ".", arena);
    var environ: std.process.Environ.Map = .init(arena);
    try environ.put("XDG_RUNTIME_DIR", dir);

    const address: std.Io.net.UnixAddress = try .init(try std.fmt.allocPrint(arena, "{s}/aerogel/daemon.sock", .{dir}));
    var daemon: Daemon = .{ .server = try address.listen(io, .{}), .reply = reply };
    defer daemon.server.deinit(io);
    const thread = try std.Thread.spawn(.{}, Daemon.serve, .{&daemon});
    var tabs: TabAudio = .{ .environ_map = &environ };
    const result = tabs.run(arena, command);
    thread.join();
    return .{ (try result).text, try arena.dupe(u8, daemon.request[0..daemon.len]) };
}

test "tabs are listed only while the extension is connected" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tabs = "[{\"id\":7,\"volume\":40}]";
    const listed = try ask(a, .list, "{\"id\":1,\"result\":{\"channel\":\"tab-audio\",\"connected\":true,\"value\":" ++ tabs ++ "}}\n");
    try std.testing.expectEqualStrings(tabs, listed[0]);
    const closed = try ask(a, .list, "{\"id\":1,\"result\":{\"channel\":\"tab-audio\",\"connected\":false,\"value\":" ++ tabs ++ "}}\n");
    try std.testing.expectEqualStrings("[]", closed[0]);
}

test "a volume is sent to the extension" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const sent = try ask(arena.allocator(), .{ .volume = .{ .id = 7, .percent = 25 } }, "{\"id\":1,\"result\":{\"sent\":1}}\n");
    try std.testing.expect(std.mem.indexOf(u8, sent[1], "\"tab-audio\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, sent[1], "{\"action\":\"volume\",\"tabId\":7,\"percent\":25}") != null);
}
