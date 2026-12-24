// Changing a mounted archive. New contents go to files of their own (Changes.zig); once nothing
// has changed for a moment, and at the end, the archive is written anew with them and replaced.
// Entries that did not change are copied as they are.

const std = @import("std");
const Changes = @import("Changes.zig");
const dialog = @import("dialog.zig");
const safety = @import("safety.zig");
const sz = @import("sevenzip.zig");
const zutil = @import("zutil.zig");
const fuse_fs = @import("fuse_fs.zig");

const c = @import("c");
const io = &zutil.io;

const FuseServer = fuse_fs.FuseServer;
const Inode = fuse_fs.Inode;
const S = std.os.linux.S;

pub fn addOps(ops: *c.struct_fuse_lowlevel_ops) void {
    ops.create = opCreate;
    ops.write = opWrite;
    ops.setattr = opSetattr;
    ops.mkdir = opMkdir;
    ops.symlink = opSymlink;
    ops.unlink = opUnlink;
    ops.rmdir = opRmdir;
    ops.rename = opRename;
    ops.fsync = opFsync;
}

// --- Changing the tree -------------------------------------------------------------------------

fn errnoOf(err: anyerror) c_int {
    return @intCast(switch (err) {
        error.FileNotFound => c.ENOENT,
        error.PathAlreadyExists => c.EEXIST,
        error.NotDir => c.ENOTDIR,
        error.IsDir => c.EISDIR,
        error.DirNotEmpty => c.ENOTEMPTY,
        error.InvalidArg => c.EINVAL,
        error.AccessDenied, error.WrongPassword, error.Cancelled => c.EACCES,
        error.PermissionDenied => c.EPERM,
        error.NotSupported => c.EOPNOTSUPP,
        error.NoSpaceLeft => c.ENOSPC,
        error.FileTooBig => c.EFBIG,
        error.OutOfMemory => c.ENOMEM,
        error.ReadOnly => c.EROFS,
        else => c.EIO,
    });
}

/// Before every change. In an encrypted archive this asks for the password, if it was not needed
/// yet, and makes sure that it is right: new files are encrypted with it.
fn begin(s: *FuseServer) !*Changes {
    const changes = s.changes orelse return error.ReadOnly;
    changes.copy_lock.lockUncancelable(io.*);
    defer changes.copy_lock.unlock(io.*);
    if (changes.password_checked) return changes;

    var smallest: ?*const sz.Entry = null;
    for (s.archive.entries) |*e| {
        if (!e.is_encrypted or e.size == 0) continue;
        if (smallest == null or e.size < smallest.?.size) smallest = e;
    }
    if (smallest) |e| {
        // Reading at the end waits until the whole entry was decoded and its checksum compared.
        var byte: [1]u8 = undefined;
        _ = try s.cache.readAt(e.index, e.size, &byte, null);
    }
    changes.password_checked = true;
    return changes;
}

fn directory(s: *FuseServer, ino: u64) !*Inode {
    const node = s.nodeLocked(ino) orelse return error.FileNotFound;
    if (node.removed) return error.FileNotFound;
    if (node.kind != .dir) return error.NotDir;
    return node;
}

fn child(s: *FuseServer, parent: *Inode, name: []const u8) !*Inode {
    return s.inodes.items[parent.child_map.get(name) orelse return error.FileNotFound];
}

/// Adds a new node. The tree must be locked.
fn addNode(s: *FuseServer, parent_ino: u64, name: []const u8, kind: Inode.Kind, mode: u32) !*Inode {
    const parent = try directory(s, parent_ino);
    if (!safety.isSafeName(name) or std.mem.indexOfScalar(u8, name, '\\') != null) return error.InvalidArg;
    if (parent.child_map.contains(name)) return error.PathAlreadyExists;
    const node = try s.createInode(parent_ino, name, kind, mode);
    try s.inodes.append(s.allocator, node);
    node.touch();
    node.created = true;
    try link(s, parent, node);
    return node;
}

fn link(s: *FuseServer, parent: *Inode, node: *Inode) !void {
    try parent.children.append(s.allocator, node.id);
    try parent.child_map.put(node.name, node.id);
    node.parent = parent.id;
    parent.touch();
}

/// Takes `node` out of its folder. Its place stays, as a program may be listing the folder.
fn unlink(s: *FuseServer, node: *Inode) void {
    const parent = s.inodes.items[node.parent];
    _ = parent.child_map.remove(node.name);
    std.mem.replaceScalar(u64, parent.children.items, node.id, 0);
    parent.touch();
}

fn remove(s: *FuseServer, node: *Inode) void {
    unlink(s, node);
    node.removed = true;
    if (node.open_count == 0) dropContents(s, node);
}

/// Deletes the contents of a file that was removed and is no longer open.
pub fn dropContents(s: *FuseServer, node: *Inode) void {
    if (node.staged) s.changes.?.dir.deleteFile(io.*, Changes.fileName(node.id).slice()) catch {};
}

/// Gives `node` a file of its own for its contents: those in the archive if `keep`, or none.
fn stage(s: *FuseServer, changes: *Changes, node: *Inode, keep: bool) !void {
    if (node.kind != .file) return error.InvalidArg;
    changes.copy_lock.lockUncancelable(io.*);
    defer changes.copy_lock.unlock(io.*);
    if (node.staged) return;

    const name = Changes.fileName(node.id);
    const file = try changes.dir.createFile(io.*, name.slice(), .{ .permissions = .fromMode(0o600) });
    defer file.close(io.*);
    errdefer changes.dir.deleteFile(io.*, name.slice()) catch {};
    if (keep and node.size > 0) {
        const buf = try s.allocator.alloc(u8, 1 << 20);
        defer s.allocator.free(buf);
        var pos: u64 = 0;
        while (pos < node.size) {
            const n = try s.cache.readAt(node.entry_index.?, pos, buf, null);
            if (n == 0) return error.IoError;
            try file.writePositionalAll(io.*, buf[0..n], pos);
            pos += n;
        }
    }
    s.lock();
    defer s.unlock();
    node.staged = true;
    if (!keep) node.size = 0;
}

fn resize(s: *FuseServer, node: *Inode, size: u64) !void {
    const changes = try begin(s);
    try stage(s, changes, node, size > 0);
    const file = try changes.dir.openFile(io.*, Changes.fileName(node.id).slice(), .{ .mode = .read_write });
    defer file.close(io.*);
    try file.setLength(io.*, size);
    s.lock();
    defer s.unlock();
    node.size = size;
    node.touch();
    changes.note();
}

/// For opening with O_TRUNC.
pub fn truncate(s: *FuseServer, node: *Inode) c_int {
    resize(s, node, 0) catch |err| return errnoOf(err);
    return 0;
}

fn setAttributes(s: *FuseServer, node: *Inode, attr: *const c.struct_stat, to_set: c_int) !void {
    if (to_set & c.FUSE_SET_ATTR_UID != 0 and attr.st_uid != s.uid) return error.PermissionDenied;
    if (to_set & c.FUSE_SET_ATTR_GID != 0 and attr.st_gid != s.gid) return error.PermissionDenied;
    if (to_set & c.FUSE_SET_ATTR_SIZE != 0) try resize(s, node, std.math.cast(u64, attr.st_size) orelse return error.InvalidArg);

    const mode = (node.mode & S.IFMT) | (attr.st_mode & 0o777);
    if (to_set & c.FUSE_SET_ATTR_MODE != 0 and mode != node.mode) {
        const changes = try begin(s);
        // zip can only store another mode along with the contents.
        if (node.kind == .file) try stage(s, changes, node, true) else if (!node.created) return error.NotSupported;
        s.lock();
        defer s.unlock();
        node.mode = mode;
        changes.note();
    }
    if (to_set & (c.FUSE_SET_ATTR_MTIME | c.FUSE_SET_ATTR_MTIME_NOW) != 0) {
        const changes = try begin(s);
        s.lock();
        defer s.unlock();
        node.touch();
        if (to_set & c.FUSE_SET_ATTR_MTIME_NOW == 0) {
            node.mtime_sec = attr.st_mtim.tv_sec;
            node.mtime_nsec = @intCast(attr.st_mtim.tv_nsec);
        }
        node.retimed = true;
        changes.note();
    }
}

fn makeFile(s: *FuseServer, parent: u64, name: []const u8, mode: u32) !*Inode {
    const changes = try begin(s);
    const node = blk: {
        s.lock();
        defer s.unlock();
        const node = try addNode(s, parent, name, .file, S.IFREG | (mode & 0o777));
        node.open_count = 1;
        node.writer_count = 1;
        s.open_files += 1;
        break :blk node;
    };
    stage(s, changes, node, false) catch |err| {
        s.lock();
        defer s.unlock();
        node.open_count = 0;
        node.writer_count = 0;
        s.open_files -= 1;
        remove(s, node);
        return err;
    };
    changes.note();
    return node;
}

fn makeOther(s: *FuseServer, parent: u64, name: []const u8, kind: Inode.Kind, mode: u32, target: []const u8) !*Inode {
    const changes = try begin(s);
    s.lock();
    defer s.unlock();
    // Without a trash folder in the archive, file managers offer to delete for good instead.
    if (parent == c.FUSE_ROOT_ID and std.mem.startsWith(u8, name, ".Trash")) return error.PermissionDenied;
    const target_copy = try s.allocator.dupe(u8, target);
    errdefer s.allocator.free(target_copy);
    const node = try addNode(s, parent, name, kind, mode);
    node.symlink_target = target_copy;
    node.size = target.len;
    changes.note();
    return node;
}

fn removeNamed(s: *FuseServer, parent: u64, name: []const u8, dir: bool) !void {
    const changes = try begin(s);
    s.lock();
    defer s.unlock();
    const node = try child(s, try directory(s, parent), name);
    if (dir and node.kind != .dir) return error.NotDir;
    if (!dir and node.kind == .dir) return error.IsDir;
    if (node.child_map.count() > 0) return error.DirNotEmpty;
    remove(s, node);
    changes.note();
}

fn rename(s: *FuseServer, old_parent: u64, old_name: []const u8, new_parent: u64, new_name: []const u8, flags: c_uint) !void {
    const no_replace = 1; // RENAME_NOREPLACE
    if (flags & ~@as(c_uint, no_replace) != 0) return error.InvalidArg;
    if (!safety.isSafeName(new_name) or std.mem.indexOfScalar(u8, new_name, '\\') != null) return error.InvalidArg;
    const changes = try begin(s);
    s.lock();
    defer s.unlock();
    const node = try child(s, try directory(s, old_parent), old_name);
    const parent = try directory(s, new_parent);
    const name = try s.allocator.dupeSentinel(u8, new_name, 0);
    errdefer s.allocator.free(name);
    try parent.children.ensureUnusedCapacity(s.allocator, 1);
    try parent.child_map.ensureUnusedCapacity(1);
    if (parent.child_map.get(new_name)) |id| {
        const old = s.inodes.items[id];
        if (old == node) return s.allocator.free(name);
        if (flags & no_replace != 0) return error.PathAlreadyExists;
        if (old.child_map.count() > 0) return error.DirNotEmpty;
        remove(s, old);
    }
    unlink(s, node);
    s.allocator.free(node.name);
    node.name = name;
    link(s, parent, node) catch unreachable; // there is room
    changes.note();
}

// --- Saving ------------------------------------------------------------------------------------

/// The node's path in the archive. The tree must be locked.
fn pathOf(s: *FuseServer, arena: std.mem.Allocator, node: *const Inode) ![:0]const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    var at = node;
    while (at.id != c.FUSE_ROOT_ID) : (at = s.inodes.items[at.parent]) try names.append(arena, at.name);
    std.mem.reverse([]const u8, names.items);
    return std.mem.joinZ(arena, "/", names.items);
}

/// Everything that is in the archive now: first what it had and still has, then what is new.
fn listItems(s: *FuseServer, arena: std.mem.Allocator, changes: *const Changes) ![]sz.CreateItem {
    s.lock();
    defer s.unlock();
    var items: std.ArrayList(sz.CreateItem) = .empty;
    for (s.archive.entries, s.entry_nodes) |e, id| {
        const node = s.inodes.items[id];
        if (node.removed or node.staged) continue;
        const path = try pathOf(s, arena, node);
        const is_root = id == c.FUSE_ROOT_ID; // "./"
        try items.append(arena, .{
            .keep = e.index,
            .new_props = !is_root and (node.retimed or !std.mem.eql(u8, path, e.path)),
            .arc_path = path,
            .size = e.size,
            .mtime_sec = node.mtime_sec,
            .mtime_nsec = node.mtime_nsec,
            .is_dir = e.is_dir,
        });
    }
    for (s.inodes.items[c.FUSE_ROOT_ID + 1 ..]) |node| {
        // Folders that only files' paths speak of need an entry once they are empty.
        const is_new = node.staged or node.created or
            (node.kind == .dir and !node.has_entry and node.child_map.count() == 0);
        if (node.removed or !is_new) continue;
        try items.append(arena, .{
            .fs_path = if (node.staged) try std.fmt.allocPrintSentinel(arena, "{s}/{d}", .{ changes.dir_path, node.id }, 0) else "",
            .arc_path = try pathOf(s, arena, node),
            .size = node.size,
            .mtime_sec = node.mtime_sec,
            .mtime_nsec = node.mtime_nsec,
            .posix_mode = node.mode,
            .is_dir = node.kind == .dir,
            .is_symlink = node.kind == .symlink,
            .symlink_target = if (node.kind == .symlink) try arena.dupeSentinel(u8, node.symlink_target, 0) else null,
        });
    }
    return items.items;
}

const Saving = struct {
    changes: *const Changes,
    count: u64,
    last: bool,

    /// Stops as soon as something changes: the result would be a mix of old and new.
    fn progress(ctx: ?*anyopaque, _: u64, _: u64) bool {
        const self: *Saving = @ptrCast(@alignCast(ctx.?));
        return self.last or self.changes.count.load(.acquire) == self.count;
    }
};

/// Writes the archive with all changes. Fails with error.Changed if there are new ones meanwhile.
fn save(s: *FuseServer, changes: *Changes, last: bool, detail: []u8) !void {
    var arena_state: std.heap.ArenaAllocator = .init(s.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const started = zutil.nowMs();

    var saving: Saving = .{ .changes = changes, .count = changes.count.load(.acquire), .last = last };
    const items = try listItems(s, arena, changes);
    const password = try s.cache.dupePassword(s.allocator);
    defer if (password) |p| zutil.freeSecret(s.allocator, p[0 .. p.len + 1]);

    const provider = s.cache.passwordProvider();
    var archive = try sz.Archive.open(s.allocator, changes.original_path, &provider, detail);
    defer archive.deinit();

    const folder = std.fs.path.dirname(changes.target) orelse "/";
    const new_path = try std.fmt.allocPrintSentinel(arena, "{s}/.md-archive-{d}.new", .{ folder, c.getpid() }, 0);
    const scratch_path = try std.fmt.allocPrintSentinel(arena, "{s}/.md-archive-{d}.tar", .{ folder, c.getpid() }, 0);
    errdefer std.Io.Dir.cwd().deleteFile(io.*, new_path) catch {};
    archive.update(new_path, scratch_path, items, password, Saving.progress, &saving, detail) catch |err|
        return if (Saving.progress(&saving, 0, 0)) err else error.Changed;
    if (!Saving.progress(&saving, 0, 0)) return error.Changed;

    const moved = try changes.replaceTarget(new_path);
    changes.saved = saving.count;
    changes.save_ms = zutil.nowMs() - started;
    if (moved) {
        const text = try std.fmt.allocPrint(arena, "The archive was changed or removed by something else. Your version is in {s}", .{changes.target});
        dialog.showError(s.allocator, "md-archive", text);
    }
}

/// Saves if there are changes and nobody is writing.
pub fn saveIfDue(s: *FuseServer) void {
    const changes = s.changes orelse return;
    if (!changes.isDue()) return;
    {
        s.lock();
        defer s.unlock();
        for (s.inodes.items) |node| if (node.writer_count > 0) return;
    }
    const count = changes.count.load(.acquire);
    var detail: [512]u8 = @splat(0);
    save(s, changes, false, &detail) catch |err| {
        if (err == error.Changed) return;
        changes.failed = count;
        report(s, changes, err, &detail, "They are still in the open folder, and are saved again after the next change and when it is closed.");
    };
}

/// Saves what is left once the archive is unmounted. If that fails, the new files are kept.
pub fn saveLast(s: *FuseServer) void {
    const changes = s.changes orelse return;
    if (!changes.isDirty()) return;
    var detail: [512]u8 = @splat(0);
    save(s, changes, true, &detail) catch |err| {
        keepUnsaved(s, changes) catch {};
        var buf: [std.fs.max_path_bytes + 64]u8 = undefined;
        const where = std.fmt.bufPrint(&buf, "The new and changed files are in {s}", .{changes.dir_path}) catch "";
        report(s, changes, err, &detail, where);
    };
}

fn report(s: *FuseServer, changes: *const Changes, err: anyerror, detail: []const u8, advice: []const u8) void {
    const why = std.mem.sliceTo(detail, 0);
    const text = std.fmt.allocPrint(s.allocator, "Could not save the changes to {s}: {s}.\n{s}", .{
        changes.target, if (why.len > 0) why else @errorName(err), advice,
    }) catch return;
    defer s.allocator.free(text);
    dialog.showError(s.allocator, "md-archive", text);
}

/// Gives the files with new contents their real names, below the folder they are in.
fn keepUnsaved(s: *FuseServer, changes: *Changes) !void {
    var arena_state: std.heap.ArenaAllocator = .init(s.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try changes.dir.deleteTree(io.*, "original");
    s.lock();
    defer s.unlock();
    for (s.inodes.items) |node| {
        if (!node.staged or node.removed) continue;
        const path = try std.fmt.allocPrint(arena, "unsaved/{s}", .{try pathOf(s, arena, node)});
        try changes.dir.createDirPath(io.*, std.fs.path.dirname(path).?);
        try changes.dir.rename(Changes.fileName(node.id).slice(), changes.dir, path, io.*);
    }
}

// --- libfuse callbacks -------------------------------------------------------------------------

const Req = c.fuse_req_t;
const Ino = c.fuse_ino_t;
const FileInfo = ?*c.struct_fuse_file_info;

fn replyDone(req: Req, result: anyerror!void) void {
    _ = c.fuse_reply_err(req, if (result) |_| 0 else |err| errnoOf(err));
}

fn replyNode(req: Req, s: *FuseServer, result: anyerror!*Inode) void {
    const node = result catch |err| return replyDone(req, err);
    const entry = s.lockedEntry(node);
    _ = c.fuse_reply_entry(req, &entry);
}

fn opCreate(req: Req, parent: Ino, name: [*c]const u8, mode: c.mode_t, _: FileInfo) callconv(.c) void {
    const s = fuse_fs.serverOf(req);
    const node = makeFile(s, parent, std.mem.span(name), mode) catch |err| return replyDone(req, err);
    const entry = s.lockedEntry(node);
    _ = c.md_reply_create(req, &entry);
}

fn opMkdir(req: Req, parent: Ino, name: [*c]const u8, mode: c.mode_t) callconv(.c) void {
    const s = fuse_fs.serverOf(req);
    replyNode(req, s, makeOther(s, parent, std.mem.span(name), .dir, S.IFDIR | (mode & 0o777), ""));
}

fn opSymlink(req: Req, target: [*c]const u8, parent: Ino, name: [*c]const u8) callconv(.c) void {
    const s = fuse_fs.serverOf(req);
    replyNode(req, s, makeOther(s, parent, std.mem.span(name), .symlink, S.IFLNK | 0o777, std.mem.span(target)));
}

fn opUnlink(req: Req, parent: Ino, name: [*c]const u8) callconv(.c) void {
    replyDone(req, removeNamed(fuse_fs.serverOf(req), parent, std.mem.span(name), false));
}

fn opRmdir(req: Req, parent: Ino, name: [*c]const u8) callconv(.c) void {
    replyDone(req, removeNamed(fuse_fs.serverOf(req), parent, std.mem.span(name), true));
}

fn opRename(req: Req, parent: Ino, name: [*c]const u8, new_parent: Ino, new_name: [*c]const u8, flags: c_uint) callconv(.c) void {
    replyDone(req, rename(fuse_fs.serverOf(req), parent, std.mem.span(name), new_parent, std.mem.span(new_name), flags));
}

fn opSetattr(req: Req, ino: Ino, attr: [*c]c.struct_stat, to_set: c_int, _: FileInfo) callconv(.c) void {
    const s = fuse_fs.serverOf(req);
    const node = s.getInode(ino) orelse return replyDone(req, error.FileNotFound);
    setAttributes(s, node, attr, to_set) catch |err| return replyDone(req, err);
    const entry = s.lockedEntry(node);
    _ = c.fuse_reply_attr(req, &entry.attr, entry.attr_timeout);
}

fn opWrite(req: Req, ino: Ino, data: [*c]const u8, size: usize, off: c.off_t, _: FileInfo) callconv(.c) void {
    const s = fuse_fs.serverOf(req);
    const node = s.getInode(ino) orelse return replyDone(req, error.FileNotFound);
    write(s, node, data[0..size], @intCast(off)) catch |err| return replyDone(req, err);
    _ = c.fuse_reply_write(req, size);
}

fn write(s: *FuseServer, node: *Inode, data: []const u8, off: u64) !void {
    const changes = try begin(s);
    try stage(s, changes, node, true);
    const file = try changes.dir.openFile(io.*, Changes.fileName(node.id).slice(), .{ .mode = .write_only });
    defer file.close(io.*);
    try file.writePositionalAll(io.*, data, off);
    s.lock();
    defer s.unlock();
    node.size = @max(node.size, off + data.len);
    node.touch();
    changes.note();
}

fn opFsync(req: Req, _: Ino, _: c_int, _: FileInfo) callconv(.c) void {
    replyDone(req, {});
}
