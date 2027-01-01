//! Desktop actions for the same roots as the host's built-in filesystem.
const std = @import("std");
const ag = @import("aerogel");
const desktop = @import("desktop_actions.zig");
const thumbnails = @import("thumbnails.zig");
const Allocator = std.mem.Allocator;

/// What may stand for itself in the path of a URI. A comma would separate items of dbus-send's array.
fn isUriPathChar(ch: u8) bool {
    return std.ascii.isAlphanumeric(ch) or std.mem.indexOfScalar(u8, "-._~/!$&'()*+;=:@", ch) != null;
}

pub const Files = struct {
    roots: []const ag.builtin_fs.Root,
    paths: []const []const u8 = &.{},
    storage: std.heap.ArenaAllocator = undefined,
    io: std.Io = undefined,
    cache: ?[]const u8 = null,

    const Path = struct { path: []const u8 };
    pub const Command = union(enum) {
        open: Path,
        reveal: Path,
        thumbs: struct { paths: []const []const u8 },
    };

    pub fn start(self: *Files, host: ag.CapabilityHost) !void {
        try self.init(host.allocator, host.io, host.environ_map);
    }

    fn init(self: *Files, allocator: Allocator, io: std.Io, env: *const std.process.Environ.Map) !void {
        self.storage = .init(allocator);
        errdefer self.storage.deinit();
        self.io = io;
        const a = self.storage.allocator();
        const home = env.get("HOME");
        const paths = try a.alloc([]const u8, self.roots.len);
        for (self.roots, paths) |root, *dir| {
            const expanded = try ag.builtin_fs.expandHome(a, root.path, home);
            if (!std.fs.path.isAbsolute(expanded)) return error.PathNotAbsolute;
            dir.* = try std.Io.Dir.realPathFileAbsoluteAlloc(io, expanded, a);
        }
        self.paths = paths;
        const cache = env.get("XDG_CACHE_HOME") orelse "";
        self.cache = if (std.fs.path.isAbsolute(cache)) try std.fs.path.join(a, &.{ cache, "thumbnails" }) else if (home) |h| try std.fs.path.join(a, &.{ h, ".cache", "thumbnails" }) else null;
    }

    /// Asks the session's file manager to open the folder of `path` with it selected, through the
    /// freedesktop FileManager1 interface, which Thunar, Nautilus, Dolphin and others implement. False if
    /// none answers. dbus-send comes with D-Bus, and keeps libdbus out of the programs that only open files.
    fn showItem(self: *Files, a: Allocator, path: []const u8) bool {
        var uri: std.Io.Writer.Allocating = .init(a);
        uri.writer.writeAll("array:string:file://") catch return false;
        std.Uri.Component.percentEncode(&uri.writer, path, isUriPathChar) catch return false;
        const result = std.process.run(a, self.io, .{
            .argv = &.{
                "dbus-send",                          "--session",                        "--print-reply", "--reply-timeout=3000",
                "--dest=org.freedesktop.FileManager1", "/org/freedesktop/FileManager1", "org.freedesktop.FileManager1.ShowItems",
                uri.written(),                        "string:",
            },
            .stdout_limit = .limited(4096),
            .stderr_limit = .limited(4096),
        }) catch return false;
        return result.term == .exited and result.term.exited == 0;
    }

    pub fn stop(self: *Files) void {
        self.storage.deinit();
    }

    const Target = struct { path: []const u8, root: []const u8, stat: std.Io.File.Stat };
    fn verify(self: *const Files, a: Allocator, path: []const u8) !Target {
        if (!std.fs.path.isAbsolute(path)) return error.PathNotAbsolute;
        if (std.mem.indexOfScalar(u8, path, 0) != null) return error.InvalidPath;
        var parts = std.mem.tokenizeScalar(u8, path, '/');
        while (parts.next()) |part| if (std.mem.eql(u8, part, "..")) return error.PathEscapesRoot;
        // O_PATH follows symlinks without opening devices for I/O or waiting on FIFOs.
        const file = try std.Io.Dir.openFileAbsolute(self.io, path, .{ .path_only = true });
        defer file.close(self.io);
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        const canonical = buf[0..try file.realPath(self.io, &buf)];
        for (self.paths) |root| {
            if (!ag.builtin_fs.isWithin(root, canonical)) continue;
            const st = try file.stat(self.io);
            if (st.kind != .file and st.kind != .directory) return error.NotRegularFile;
            return .{ .path = try a.dupe(u8, canonical), .root = root, .stat = st };
        }
        return error.OutsideRoots;
    }

    pub fn run(self: *Files, a: Allocator, cmd: Command) !ag.JsonRaw {
        switch (cmd) {
            .open, .reveal => |req| {
                const target = try self.verify(a, req.path);
                if (cmd == .reveal and self.showItem(a, target.path)) return .{ .text = "null" };
                // Without a file manager that can select it: its folder.
                const path = if (cmd == .reveal and !std.mem.eql(u8, target.path, target.root))
                    std.fs.path.dirname(target.path) orelse return error.InvalidPath
                else
                    target.path;
                try desktop.open(path, null, a, ag.utils.spawnDetached);
                return .{ .text = "null" };
            },
            .thumbs => |req| {
                if (req.paths.len > 128) return error.BatchTooLarge;
                const cache = self.cache orelse return .{ .text = "{}" };
                var urls: std.json.ArrayHashMap([]const u8) = .{};
                var remaining: usize = 4 * 1024 * 1024;
                var scratch = std.heap.ArenaAllocator.init(a);
                defer scratch.deinit();
                for (req.paths) |path| {
                    defer _ = scratch.reset(.retain_capacity);
                    const target = self.verify(scratch.allocator(), path) catch continue;
                    if (target.stat.kind != .file) continue;
                    const url = thumbnails.lookup(scratch.allocator(), self.io, cache, target.path, target.stat.mtime.nanoseconds) orelse continue;
                    if (url.len > remaining) break;
                    remaining -= url.len;
                    try urls.map.put(a, path, try a.dupe(u8, url));
                }
                return .{ .text = try std.json.Stringify.valueAlloc(a, urls, .{}) };
            },
        }
    }
};

test "desktop actions refuse symlink escapes and only return in-root cached thumbnails" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "docs");
    try tmp.dir.createDirPath(io, "thumbnails/normal");
    try tmp.dir.writeFile(io, .{ .sub_path = "docs/one", .data = "one" });
    try tmp.dir.writeFile(io, .{ .sub_path = "other", .data = "other" });
    try tmp.dir.symLink(io, "../other", "docs/escape", .{});
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const base = try tmp.dir.realPathFileAlloc(io, ".", a);
    const root = try std.fs.path.join(a, &.{ base, "docs" });
    const doc = try std.fs.path.join(a, &.{ root, "one" });
    const escape = try std.fs.path.join(a, &.{ root, "escape" });
    const other = try std.fs.path.join(a, &.{ base, "other" });
    var env: std.process.Environ.Map = .init(a);
    try env.put("HOME", root);
    try env.put("XDG_CACHE_HOME", base);
    var files: Files = .{ .roots = &.{.{ .path = "~" }} };
    try files.init(std.testing.allocator, io, &env);
    defer files.stop();
    try std.testing.expectError(error.OutsideRoots, files.run(a, .{ .open = .{ .path = escape } }));
    try std.testing.expectError(error.OutsideRoots, files.run(a, .{ .reveal = .{ .path = other } }));
    try std.testing.expectError(error.PathNotAbsolute, files.run(a, .{ .open = .{ .path = "one" } }));
    try std.testing.expectEqualStrings(root, (try files.verify(a, root)).path);
    for ([_][]const u8{ doc, other, escape }) |path| {
        const key = try thumbnails.thumbnailKey(a, path);
        const png = try std.fmt.allocPrint(a, "thumbnails/normal/{s}.png", .{key});
        try tmp.dir.writeFile(io, .{ .sub_path = png, .data = "\x89PNG\r\n\x1a\n" });
    }
    const reply = try files.run(a, .{ .thumbs = .{ .paths = &.{ doc, other, escape } } });
    try std.testing.expect(std.mem.indexOf(u8, reply.text, "data:image/png;base64,") != null);
    try std.testing.expect(std.mem.indexOf(u8, reply.text, "other") == null);
    try std.testing.expect(std.mem.indexOf(u8, reply.text, "escape") == null);
    const batch: [129][]const u8 = @splat(doc);
    try std.testing.expectError(error.BatchTooLarge, files.run(a, .{ .thumbs = .{ .paths = &batch } }));
}
