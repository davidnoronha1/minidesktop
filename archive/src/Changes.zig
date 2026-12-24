// The changes made in a mounted archive that are not in its file yet: new file contents in a
// folder of their own, and what it takes to replace the archive safely (see fuse_write.zig).

const std = @import("std");
const linux = std.os.linux;
const zutil = @import("zutil.zig");
const sz = @import("sevenzip.zig");
const fuse_mount = @import("fuse_mount.zig");

const c = @import("c");

const Changes = @This();

allocator: std.mem.Allocator,
/// Holds one file per new or changed file, named after its inode.
dir_path: []u8,
dir: std.Io.Dir,
/// The archive as it was when mounted. Saving replaces it, but entries are read from it until
/// the end, so nothing has to be renumbered.
original: std.Io.File,
/// A name for `original`, for 7-Zip to open; it needs the extension.
original_path: []u8,
/// Where to save, and what is there now.
target: []u8,
known: std.Io.File.Stat,

/// One file at a time is copied out of the archive.
copy_lock: std.Io.Mutex = .init,
/// Whether the password is known to be right, so that new files get the same one.
password_checked: bool = false,

/// Counts changes; `saved` is the count that the archive's file has.
count: std.atomic.Value(u64) = .init(0),
last_ms: std.atomic.Value(i64) = .init(0),
saved: u64 = 0,
/// The count that could not be saved. Tried again after the next change, and at the end.
failed: u64 = 0,
save_ms: i64 = 0,

/// Null if the archive can only be read: its format, or who may write to its file and folder.
pub fn init(allocator: std.mem.Allocator, archive: *const sz.Archive, path: []const u8) !?Changes {
    if (!archive.canUpdate()) return null;
    const cwd = std.Io.Dir.cwd();
    cwd.access(zutil.io, path, .{ .write = true }) catch return null;
    cwd.access(zutil.io, std.fs.path.dirname(path) orelse "/", .{ .write = true }) catch return null;

    const secret = archive.hasEncryptedNames() or for (archive.entries) |e| {
        if (e.is_encrypted) break true;
    } else false;
    // What was encrypted must not reach a disk in the clear.
    const base = try if (secret) fuse_mount.runtimeBaseDir(allocator) else cacheBaseDir(allocator);
    defer allocator.free(base);
    const dir_path = try std.fmt.allocPrint(allocator, "{s}/changes/{d}", .{ base, c.getpid() });
    errdefer allocator.free(dir_path);
    _ = try cwd.createDirPathStatus(zutil.io, dir_path, .fromMode(0o700));
    var dir = try cwd.openDir(zutil.io, dir_path, .{});
    errdefer dir.close(zutil.io);

    const original = try cwd.openFile(zutil.io, path, .{});
    errdefer original.close(zutil.io);
    const name = std.fs.path.basename(path);
    const original_path = try std.fmt.allocPrint(allocator, "{s}/original/{s}", .{ dir_path, name });
    errdefer allocator.free(original_path);
    const target = try allocator.dupe(u8, path);
    errdefer allocator.free(target);
    const fd_path = try std.fmt.allocPrint(allocator, "/proc/{d}/fd/{d}", .{ c.getpid(), original.handle });
    defer allocator.free(fd_path);
    try dir.createDirPath(zutil.io, "original");
    cwd.deleteFile(zutil.io, original_path) catch {}; // from a crashed daemon with the same pid
    try cwd.symLink(zutil.io, fd_path, original_path, .{});

    return .{
        .allocator = allocator,
        .dir_path = dir_path,
        .dir = dir,
        .original = original,
        .original_path = original_path,
        .target = target,
        .known = try original.stat(zutil.io),
    };
}

/// Forgets the changes, unless they had to be kept (see `keepUnsaved`).
pub fn deinit(self: *Changes) void {
    if (!self.isDirty()) std.Io.Dir.cwd().deleteTree(zutil.io, self.dir_path) catch {};
    self.dir.close(zutil.io);
    self.original.close(zutil.io);
    self.allocator.free(self.dir_path);
    self.allocator.free(self.original_path);
    self.allocator.free(self.target);
}

fn cacheBaseDir(allocator: std.mem.Allocator) ![]u8 {
    if (c.getenv("XDG_CACHE_HOME")) |dir| {
        if (dir[0] == '/') return std.fmt.allocPrint(allocator, "{s}/minidesktop", .{std.mem.span(dir)});
    }
    const home = c.getenv("HOME") orelse return error.NoHome;
    return std.fmt.allocPrint(allocator, "{s}/.cache/minidesktop", .{std.mem.span(home)});
}

pub fn note(self: *Changes) void {
    self.last_ms.store(zutil.nowMs(), .release);
    _ = self.count.fetchAdd(1, .acq_rel);
}

pub fn isDirty(self: *const Changes) bool {
    return self.count.load(.acquire) != self.saved;
}

/// Whether there is something to save and nothing has changed for a moment. The moment is
/// longer for an archive that takes long to write, which copying many files would repeat.
pub fn isDue(self: *const Changes) bool {
    if (!self.isDirty() or self.count.load(.acquire) == self.failed) return false;
    return zutil.nowMs() - self.last_ms.load(.acquire) >= @max(1500, 2 * self.save_ms);
}

pub const FileName = struct {
    buf: [20]u8,
    len: usize,

    pub fn slice(self: *const FileName) []const u8 {
        return self.buf[0..self.len];
    }
};

/// The name of an inode's file in `dir`.
pub fn fileName(id: u64) FileName {
    var name: FileName = .{ .buf = undefined, .len = 0 };
    name.len = (std.fmt.bufPrint(&name.buf, "{d}", .{id}) catch unreachable).len;
    return name;
}

/// Puts the finished archive at `new_path` in the place of the old one. If something else has
/// changed or removed that meanwhile, it is left alone and the new one gets a free name; true then.
pub fn replaceTarget(self: *Changes, new_path: []const u8) !bool {
    const cwd = std.Io.Dir.cwd();
    const file = try cwd.openFile(zutil.io, new_path, .{ .mode = .read_write });
    defer file.close(zutil.io);
    try file.setPermissions(zutil.io, self.known.permissions);
    try file.sync(zutil.io);

    const now: ?std.Io.File.Stat = cwd.statFile(zutil.io, self.target, .{ .follow_symlinks = false }) catch null;
    const untouched = if (now) |n|
        n.inode == self.known.inode and n.size == self.known.size and n.mtime.nanoseconds == self.known.mtime.nanoseconds
    else
        false;
    if (!untouched) {
        const dir_path = std.fs.path.dirname(self.target) orelse "/";
        var dir = try cwd.openDir(zutil.io, dir_path, .{});
        defer dir.close(zutil.io);
        const free_name = try zutil.nonClashName(self.allocator, dir, std.fs.path.basename(self.target));
        defer self.allocator.free(free_name);
        const target = try std.fs.path.join(self.allocator, &.{ dir_path, free_name });
        self.allocator.free(self.target);
        self.target = target;
    }
    const known = try file.stat(zutil.io);
    try cwd.rename(new_path, cwd, self.target, zutil.io);
    self.known = known;
    return !untouched;
}
