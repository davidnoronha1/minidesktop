const std = @import("std");
const aerogel = @import("aerogel");

pub const ClipboardCap = struct {
    io: std.Io = undefined,
    initial_query: []const u8,

    pub const Command = union(enum) {
        initial: struct {},
        list: struct {},
        preview: struct { id: []const u8 },
        copy: struct { id: []const u8 },
    };

    pub fn start(self: *ClipboardCap, host: aerogel.CapabilityHost) !void {
        self.io = host.io;
    }

    pub fn stop(_: *ClipboardCap) void {}

    pub fn run(self: *ClipboardCap, arena: std.mem.Allocator, command: Command) !aerogel.JsonRaw {
        switch (command) {
            .initial => return json(arena, self.initial_query),
            .list => return json(arena, try self.capture(arena, &.{ "cliphist", "list" }, 4 * 1024 * 1024)),
            .preview => |args| {
                const bytes = try self.decode(arena, args.id, 8 * 1024 * 1024);
                const encoder = std.base64.standard.Encoder;
                return json(arena, encoder.encode(try arena.alloc(u8, encoder.calcSize(bytes.len)), bytes));
            },
            .copy => |args| {
                const bytes = try self.decode(arena, args.id, 64 * 1024 * 1024);
                const argv: []const []const u8 = if (isUriList(bytes))
                    &.{ "wl-copy", "--type", "text/uri-list" }
                else
                    &.{"wl-copy"};
                var child = try std.process.spawn(self.io, .{
                    .argv = argv,
                    .stdin = .pipe,
                    .stdout = .ignore,
                    .stderr = .ignore,
                });
                defer child.kill(self.io);
                const pipe = child.stdin.?;
                try pipe.writeStreamingAll(self.io, bytes);
                pipe.close(self.io);
                child.stdin = null;
                const term = try child.wait(self.io);
                if (term != .exited or term.exited != 0) return error.ClipboardCopyFailed;
                return .{ .text = "null" };
            },
        }
    }

    fn decode(self: *ClipboardCap, arena: std.mem.Allocator, id: []const u8, limit: usize) ![]const u8 {
        _ = std.fmt.parseUnsigned(u64, id, 10) catch return error.InvalidClipboardEntry;
        return self.capture(arena, &.{ "cliphist", "decode", id }, limit);
    }

    pub fn isUriList(bytes: []const u8) bool {
        var found = false;
        var lines = std.mem.splitScalar(u8, bytes, '\n');
        while (lines.next()) |raw| {
            const line = std.mem.trim(u8, raw, " \t\r");
            if (line.len == 0 or line[0] == '#') continue;
            if (!std.mem.startsWith(u8, line, "file://")) return false;
            found = true;
        }
        return found;
    }

    pub fn isEmptyHistoryError(stderr: []const u8) bool {
        return std.mem.indexOf(u8, stderr, "please store something first") != null;
    }

    fn capture(self: *ClipboardCap, arena: std.mem.Allocator, argv: []const []const u8, limit: usize) ![]const u8 {
        const result = try std.process.run(arena, self.io, .{
            .argv = argv,
            .stdout_limit = .limited(limit),
            .stderr_limit = .limited(4096),
        });
        if (result.term != .exited or result.term.exited != 0) {
            if (std.mem.eql(u8, argv[1], "list") and isEmptyHistoryError(result.stderr)) return "";
            return error.ClipboardHistoryCommandFailed;
        }
        return result.stdout;
    }

    fn json(arena: std.mem.Allocator, value: []const u8) !aerogel.JsonRaw {
        return .{ .text = try std.json.Stringify.valueAlloc(arena, value, .{}) };
    }
};
