const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

pub const Kind = enum {
    file,
    directory,
    symlink,
    other,

    pub fn fromFileKind(k: std.Io.File.Kind) Kind {
        return switch (k) {
            .file => .file,
            .directory => .directory,
            .sym_link => .symlink,
            else => .other,
        };
    }

    pub fn toString(self: Kind) []const u8 {
        return switch (self) {
            .file => "file",
            .directory => "directory",
            .symlink => "symlink",
            .other => "other",
        };
    }
};

pub const Entry = struct {
    name: []u8,
    kind: Kind,
    size: u64,
    mtime_ms: i64,
    hidden: bool,
};

pub const DirListing = struct {
    path: []u8,
    parent: ?[]u8,
    entries: []Entry,

    pub fn deinit(self: *DirListing, allocator: Allocator) void {
        allocator.free(self.path);
        if (self.parent) |p| allocator.free(p);
        for (self.entries) |e| allocator.free(e.name);
        allocator.free(self.entries);
    }
};

pub const StatInfo = struct {
    exists: bool,
    path: []u8,
    kind: Kind = .other,
    size: u64 = 0,
    mtime_ms: i64 = 0,

    pub fn deinit(self: *StatInfo, allocator: Allocator) void {
        allocator.free(self.path);
    }
};

fn isHiddenName(name: []const u8) bool {
    return name.len > 0 and name[0] == '.';
}

fn entryLessThan(_: void, a: Entry, b: Entry) bool {
    const a_dir = a.kind == .directory;
    const b_dir = b.kind == .directory;
    if (a_dir != b_dir) return a_dir;
    return std.ascii.orderIgnoreCase(a.name, b.name) == .lt;
}

/// Resolve the user's home directory across POSIX and Windows.
pub fn homeDir(allocator: Allocator, environ_map: *const std.process.Environ.Map) ![]u8 {
    if (environ_map.get("HOME")) |h| {
        if (h.len > 0) return allocator.dupe(u8, h);
    }
    if (environ_map.get("USERPROFILE")) |h| {
        if (h.len > 0) return allocator.dupe(u8, h);
    }
    if (environ_map.get("HOMEDRIVE")) |drive| {
        if (environ_map.get("HOMEPATH")) |path| {
            return std.fmt.allocPrint(allocator, "{s}{s}", .{ drive, path });
        }
    }
    return allocator.dupe(u8, if (builtin.os.tag == .windows) "C:\\" else "/");
}

/// List a directory on the real filesystem, sorted directories-first.
pub fn listDir(
    allocator: Allocator,
    io: std.Io,
    path: []const u8,
    show_hidden: bool,
) !DirListing {
    const target = if (path.len == 0) "." else path;
    const resolved_z = try std.Io.Dir.cwd().realPathFileAlloc(io, target, allocator);
    defer allocator.free(resolved_z);
    const resolved = try allocator.dupe(u8, resolved_z);
    errdefer allocator.free(resolved);

    const parent: ?[]u8 = if (std.fs.path.dirname(resolved)) |p|
        if (!std.mem.eql(u8, p, resolved)) try allocator.dupe(u8, p) else null
    else
        null;
    errdefer if (parent) |p| allocator.free(p);

    var dir = try std.Io.Dir.openDirAbsolute(io, resolved, .{ .iterate = true });
    defer dir.close(io);

    var entries: std.ArrayList(Entry) = .empty;
    errdefer {
        for (entries.items) |e| allocator.free(e.name);
        entries.deinit(allocator);
    }

    var it = dir.iterate();
    while (try it.next(io)) |item| {
        const hidden = isHiddenName(item.name);
        if (hidden and !show_hidden) continue;

        var kind = Kind.fromFileKind(item.kind);
        var size: u64 = 0;
        var mtime_ms: i64 = 0;

        if (dir.statFile(io, item.name, .{})) |st| {
            kind = Kind.fromFileKind(st.kind);
            size = st.size;
            mtime_ms = @intCast(@divTrunc(st.mtime.nanoseconds, std.time.ns_per_ms));
        } else |_| {
            // Broken symlink or unreadable entry: keep basic info from dirent.
        }

        const name_dup = try allocator.dupe(u8, item.name);
        errdefer allocator.free(name_dup);
        try entries.append(allocator, .{
            .name = name_dup,
            .kind = kind,
            .size = size,
            .mtime_ms = mtime_ms,
            .hidden = hidden,
        });
    }

    const owned = try entries.toOwnedSlice(allocator);
    std.mem.sort(Entry, owned, {}, entryLessThan);

    return .{
        .path = resolved,
        .parent = parent,
        .entries = owned,
    };
}

/// Stat a path; returns `exists = false` if missing instead of erroring.
pub fn statPath(allocator: Allocator, io: std.Io, path: []const u8) !StatInfo {
    const owned_path = try allocator.dupe(u8, path);
    errdefer allocator.free(owned_path);

    if (path.len == 0) {
        return .{ .exists = false, .path = owned_path };
    }

    const st = std.Io.Dir.cwd().statFile(io, path, .{}) catch |err| switch (err) {
        error.FileNotFound, error.NotDir => return .{ .exists = false, .path = owned_path },
        else => return err,
    };

    return .{
        .exists = true,
        .path = owned_path,
        .kind = Kind.fromFileKind(st.kind),
        .size = st.size,
        .mtime_ms = @intCast(@divTrunc(st.mtime.nanoseconds, std.time.ns_per_ms)),
    };
}

/// Create a directory (fails if empty or already exists).
pub fn makeDir(io: std.Io, path: []const u8) !void {
    if (path.len == 0) return error.InvalidPath;
    if (std.fs.path.isAbsolute(path)) {
        try std.Io.Dir.createDirAbsolute(io, path, .default_dir);
    } else {
        try std.Io.Dir.cwd().createDir(io, path, .default_dir);
    }
}

// ---------------------------------------------------------------------------
// Unit tests
// ---------------------------------------------------------------------------

test "fs_ops: homeDir reads HOME and USERPROFILE" {
    const alloc = std.testing.allocator;

    var env1 = std.process.Environ.Map.init(alloc);
    defer env1.deinit();
    try env1.put("HOME", "/home/alice");
    const h1 = try homeDir(alloc, &env1);
    defer alloc.free(h1);
    try std.testing.expectEqualStrings("/home/alice", h1);

    var env2 = std.process.Environ.Map.init(alloc);
    defer env2.deinit();
    try env2.put("USERPROFILE", "C:\\Users\\Bob");
    const h2 = try homeDir(alloc, &env2);
    defer alloc.free(h2);
    try std.testing.expectEqualStrings("C:\\Users\\Bob", h2);
}

test "fs_ops: listDir, statPath, and makeDir" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const base_z = try tmp.dir.realPathFileAlloc(io, ".", alloc);
    defer alloc.free(base_z);

    // Create files and subdirectories.
    try tmp.dir.createDir(io, "alpha_dir", .default_dir);
    {
        var f = try tmp.dir.createFile(io, "zeta.txt", .{});
        defer f.close(io);
        try f.writeStreamingAll(io, "hello");
    }
    {
        var f = try tmp.dir.createFile(io, "Beta.txt", .{});
        defer f.close(io);
        try f.writeStreamingAll(io, "hi");
    }
    {
        var f = try tmp.dir.createFile(io, ".hidden", .{});
        defer f.close(io);
        try f.writeStreamingAll(io, "shh");
    }

    // Hidden excluded by default.
    var visible = try listDir(alloc, io, base_z, false);
    defer visible.deinit(alloc);
    try std.testing.expectEqual(@as(usize, 3), visible.entries.len);
    // Directories first, then case-insensitive alphabetical.
    try std.testing.expectEqualStrings("alpha_dir", visible.entries[0].name);
    try std.testing.expectEqual(Kind.directory, visible.entries[0].kind);
    try std.testing.expectEqualStrings("Beta.txt", visible.entries[1].name);
    try std.testing.expectEqual(@as(u64, 2), visible.entries[1].size);
    try std.testing.expectEqualStrings("zeta.txt", visible.entries[2].name);
    try std.testing.expectEqual(@as(u64, 5), visible.entries[2].size);
    try std.testing.expect(visible.parent != null);

    // Hidden included when requested.
    var all = try listDir(alloc, io, base_z, true);
    defer all.deinit(alloc);
    try std.testing.expectEqual(@as(usize, 4), all.entries.len);

    // mkdir + statPath
    const new_dir = try std.fs.path.join(alloc, &.{ base_z, "created_dir" });
    defer alloc.free(new_dir);
    try makeDir(io, new_dir);

    var st_dir = try statPath(alloc, io, new_dir);
    defer st_dir.deinit(alloc);
    try std.testing.expect(st_dir.exists);
    try std.testing.expectEqual(Kind.directory, st_dir.kind);

    const file_path = try std.fs.path.join(alloc, &.{ base_z, "zeta.txt" });
    defer alloc.free(file_path);
    var st_file = try statPath(alloc, io, file_path);
    defer st_file.deinit(alloc);
    try std.testing.expect(st_file.exists);
    try std.testing.expectEqual(Kind.file, st_file.kind);
    try std.testing.expectEqual(@as(u64, 5), st_file.size);

    const missing_path = try std.fs.path.join(alloc, &.{ base_z, "nope.txt" });
    defer alloc.free(missing_path);
    var st_missing = try statPath(alloc, io, missing_path);
    defer st_missing.deinit(alloc);
    try std.testing.expect(!st_missing.exists);
}
