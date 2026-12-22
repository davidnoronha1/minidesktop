// Pure Zig concurrent read-only FUSE filesystem server over /dev/fuse.
//
// Handles: INIT, LOOKUP, FORGET, BATCH_FORGET, GETATTR, READLINK, OPENDIR,
// READDIR, READDIRPLUS, RELEASEDIR, OPEN, READ, RELEASE, STATFS, ACCESS,
// DESTROY, INTERRUPT. All write/mutation opcodes return -EROFS.

const std = @import("std");
const proto = @import("fuse_proto.zig");
const sz = @import("sevenzip.zig");
const cache_mod = @import("cache.zig");
const safety = @import("safety.zig");
const sync = @import("sync.zig");
const fuse_mount = @import("fuse_mount.zig");

const c = @import("c");

const S_IFDIR: u32 = 0o040000;
const S_IFREG: u32 = 0o100000;
const S_IFLNK: u32 = 0o120000;

const NodeKind = enum { dir, file, symlink };

const Inode = struct {
    id: u64,
    parent: u64,
    name: []u8, // basename (empty for root)
    kind: NodeKind,
    entry_index: ?u32 = null, // archive entry index for file/symlink
    size: u64 = 0,
    has_size: bool = true,
    mtime_sec: i64 = 0,
    mtime_nsec: u32 = 0,
    mode: u32 = 0,
    symlink_target: []u8 = &.{},
    children: std.ArrayList(u64) = .empty,
    child_map: std.StringHashMap(u64),
    lookup_count: std.atomic.Value(u64) = std.atomic.Value(u64).init(0),
};

const ActiveReq = struct {
    unique: u64,
    cancelled: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
};

const JobItem = struct {
    data: []u8,
};

pub const ServerOptions = struct {
    idle_timeout_sec: u64 = 0, // 0 = no auto-unmount
    num_workers: usize = 8,
    cache_cap: u64 = safety.Limits.default_cache_cap,
    allow_dialog: bool = true,
};

pub const FuseServer = struct {
    allocator: std.mem.Allocator,
    fuse_fd: i32,
    mountpoint: []u8,
    uid: u32,
    gid: u32,
    now_sec: i64,
    inodes: std.ArrayList(*Inode) = .empty,
    cache: *cache_mod.CacheManager,
    opts: ServerOptions,
    write_mu: sync.Mutex = .{},
    queue_mu: sync.Mutex = .{},
    queue_cond: sync.Cond = .{},
    queue: std.ArrayList(JobItem) = .empty,
    active_mu: sync.Mutex = .{},
    active_reqs: std.AutoHashMap(u64, *ActiveReq),
    stopping: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    last_activity_ms: std.atomic.Value(i64) = std.atomic.Value(i64).init(0),
    total_files: u64 = 0,
    total_bytes: u64 = 0,

    pub fn init(
        allocator: std.mem.Allocator,
        archive: *const sz.Archive,
        fuse_fd: i32,
        mountpoint: []const u8,
        cache_dir: []const u8,
        initial_password: ?[]const u8,
        opts: ServerOptions,
    ) !*FuseServer {
        const self = try allocator.create(FuseServer);
        errdefer allocator.destroy(self);

        const cm = try cache_mod.CacheManager.init(
            allocator,
            archive,
            cache_dir,
            opts.cache_cap,
            initial_password,
            opts.allow_dialog,
        );
        errdefer cm.deinit();

        const mp_dup = try allocator.dupe(u8, mountpoint);
        errdefer allocator.free(mp_dup);

        var ts: c.struct_timespec = undefined;
        _ = c.clock_gettime(c.CLOCK_REALTIME, &ts);

        self.* = .{
            .allocator = allocator,
            .fuse_fd = fuse_fd,
            .mountpoint = mp_dup,
            .uid = @intCast(c.getuid()),
            .gid = @intCast(c.getgid()),
            .now_sec = ts.tv_sec,
            .cache = cm,
            .opts = opts,
            .active_reqs = std.AutoHashMap(u64, *ActiveReq).init(allocator),
        };
        self.write_mu.init();
        self.queue_mu.init();
        self.queue_cond.init();
        self.active_mu.init();
        self.last_activity_ms.store(sync.monotonicMs(), .release);

        // Slot 0 unused so inode IDs == indices (root = 1)
        const dummy = try self.createInode(0, "", .dir, 0o555 | S_IFDIR);
        try self.inodes.append(allocator, dummy);
        const root = try self.createInode(1, "", .dir, 0o555 | S_IFDIR);
        root.mtime_sec = self.now_sec;
        try self.inodes.append(allocator, root);

        // Populate directory tree from archive entries (ignoring unsafe paths!)
        try self.buildTree(archive);

        return self;
    }

    pub fn deinit(self: *FuseServer) void {
        self.stopping.store(true, .release);
        self.cache.deinit();

        for (self.queue.items) |it| self.allocator.free(it.data);
        self.queue.deinit(self.allocator);

        for (self.inodes.items) |node| {
            self.allocator.free(node.name);
            if (node.symlink_target.len > 0) self.allocator.free(node.symlink_target);
            node.children.deinit(self.allocator);
            node.child_map.deinit();
            self.allocator.destroy(node);
        }
        self.inodes.deinit(self.allocator);

        self.active_reqs.deinit();
        self.active_mu.deinit();
        self.queue_cond.deinit();
        self.queue_mu.deinit();
        self.write_mu.deinit();

        if (self.fuse_fd >= 0) _ = c.close(self.fuse_fd);
        self.allocator.free(self.mountpoint);
        self.allocator.destroy(self);
    }

    fn createInode(self: *FuseServer, parent: u64, name: []const u8, kind: NodeKind, mode: u32) !*Inode {
        const node = try self.allocator.create(Inode);
        node.* = .{
            .id = self.inodes.items.len,
            .parent = parent,
            .name = try self.allocator.dupe(u8, name),
            .kind = kind,
            .mode = mode,
            .child_map = std.StringHashMap(u64).init(self.allocator),
            .mtime_sec = self.now_sec,
        };
        return node;
    }

    fn ensureChildDir(self: *FuseServer, parent_id: u64, name: []const u8, mtime_sec: i64, mtime_nsec: u32) !u64 {
        const parent = self.inodes.items[parent_id];
        if (parent.child_map.get(name)) |existing_id| {
            return existing_id;
        }
        const node = try self.createInode(parent_id, name, .dir, S_IFDIR | 0o555);
        node.mtime_sec = mtime_sec;
        node.mtime_nsec = mtime_nsec;
        try self.inodes.append(self.allocator, node);
        const id = node.id;
        try parent.children.append(self.allocator, id);
        try parent.child_map.put(node.name, id);
        return id;
    }

    fn buildTree(self: *FuseServer, archive: *const sz.Archive) !void {
        for (archive.entries()) |e| {
            if (e.unsafe_path or e.path.len == 0) continue;
            // Enforce bomb sanity check on advertised size
            if (safety.checkEntrySize(e.size)) |_| {} else |_| continue;

            var parent_id: u64 = proto.FUSE_ROOT_ID;
            var it = std.mem.splitScalar(u8, e.path, '/');
            var prev = it.next() orelse continue;
            while (it.next()) |next| {
                if (!safety.isSafeName(prev)) break;
                parent_id = try self.ensureChildDir(parent_id, prev, self.now_sec, 0);
                prev = next;
            }
            if (!safety.isSafeName(prev)) continue;

            const mt_sec: i64 = if (e.has_mtime) e.mtime_sec else self.now_sec;
            const mt_nsec: u32 = if (e.has_mtime) e.mtime_nsec else 0;

            if (e.is_dir) {
                const did = try self.ensureChildDir(parent_id, prev, mt_sec, mt_nsec);
                self.inodes.items[did].mtime_sec = mt_sec;
                self.inodes.items[did].mtime_nsec = mt_nsec;
                continue;
            }

            const parent = self.inodes.items[parent_id];
            if (parent.child_map.get(prev) != null) continue; // skip duplicate path

            const kind: NodeKind = if (e.is_symlink) .symlink else .file;
            const mode: u32 = blk: {
                if (e.is_symlink) break :blk S_IFLNK | 0o777;
                if (e.has_posix_mode) {
                    // Strip write bits (read-only mount!) and keep safe exec bit
                    const perms = (e.posix_mode & 0o555) | 0o444;
                    break :blk S_IFREG | perms;
                }
                break :blk S_IFREG | 0o444;
            };

            const node = try self.createInode(parent_id, prev, kind, mode);
            node.entry_index = e.index;
            node.size = if (e.is_symlink) e.symlink_target.len else e.size;
            node.has_size = if (e.is_symlink) true else e.has_size;
            node.mtime_sec = mt_sec;
            node.mtime_nsec = mt_nsec;
            if (e.is_symlink and e.symlink_target.len > 0) {
                node.symlink_target = try self.allocator.dupe(u8, e.symlink_target);
            }
            try self.inodes.append(self.allocator, node);
            try parent.children.append(self.allocator, node.id);
            try parent.child_map.put(node.name, node.id);

            self.total_files += 1;
            self.total_bytes +|= node.size;
        }
    }

    fn fillAttr(self: *FuseServer, node: *const Inode) proto.Attr {
        const nlink: u32 = if (node.kind == .dir) @intCast(2 + node.children.items.len) else 1;
        const size: u64 = if (node.kind == .dir) 4096 else node.size;
        const blocks: u64 = (size + 511) / 512;
        const sec: u64 = if (node.mtime_sec >= 0) @intCast(node.mtime_sec) else 0;
        return .{
            .ino = node.id,
            .size = size,
            .blocks = blocks,
            .atime = sec,
            .mtime = sec,
            .ctime = sec,
            .atimensec = node.mtime_nsec,
            .mtimensec = node.mtime_nsec,
            .ctimensec = node.mtime_nsec,
            .mode = node.mode,
            .nlink = nlink,
            .uid = self.uid,
            .gid = self.gid,
            .rdev = 0,
            .blksize = 4096,
            .flags = 0,
        };
    }

    fn fillEntryOut(self: *FuseServer, node: *const Inode) proto.EntryOut {
        return .{
            .nodeid = node.id,
            .generation = 1,
            .entry_valid = 60,
            .attr_valid = 60,
            .entry_valid_nsec = 0,
            .attr_valid_nsec = 0,
            .attr = self.fillAttr(node),
        };
    }

    fn writeReplyRaw(self: *FuseServer, unique: u64, err_code: i32, payload: []const u8) void {
        const hdr = proto.OutHeader{
            .len = @intCast(@sizeOf(proto.OutHeader) + payload.len),
            .@"error" = err_code,
            .unique = unique,
        };
        var iovs = [_]std.posix.iovec_const{
            .{ .base = std.mem.asBytes(&hdr).ptr, .len = @sizeOf(proto.OutHeader) },
            .{ .base = payload.ptr, .len = payload.len },
        };
        const iov_cnt: c_int = if (payload.len > 0) 2 else 1;
        self.write_mu.lock();
        defer self.write_mu.unlock();
        _ = writevAll(self.fuse_fd, &iovs, iov_cnt);
    }

    fn replyError(self: *FuseServer, unique: u64, errno_pos: i32) void {
        self.writeReplyRaw(unique, -errno_pos, &.{});
    }

    fn replyStruct(self: *FuseServer, unique: u64, value: anytype) void {
        self.writeReplyRaw(unique, 0, std.mem.asBytes(&value));
    }

    fn getInode(self: *FuseServer, nodeid: u64) ?*Inode {
        if (nodeid == 0 or nodeid >= self.inodes.items.len) return null;
        return self.inodes.items[nodeid];
    }

    fn handleRequest(self: *FuseServer, req: []const u8) void {
        if (req.len < @sizeOf(proto.InHeader)) return;
        const hdr: *align(1) const proto.InHeader = @ptrCast(req.ptr);
        const body = req[@sizeOf(proto.InHeader)..];
        const op: proto.Opcode = @enumFromInt(hdr.opcode);

        self.last_activity_ms.store(sync.monotonicMs(), .release);

        switch (op) {
            .init => self.handleInit(hdr, body),
            .lookup => self.handleLookup(hdr, body),
            .forget => self.handleForget(hdr, body),
            .batch_forget => self.handleBatchForget(body),
            .getattr => self.handleGetattr(hdr),
            .readlink => self.handleReadlink(hdr),
            .opendir => self.handleOpendir(hdr),
            .readdir => self.handleReaddir(hdr, body, false),
            .readdirplus => self.handleReaddir(hdr, body, true),
            .releasedir => self.writeReplyRaw(hdr.unique, 0, &.{}),
            .open => self.handleOpen(hdr, body),
            .read => self.handleRead(hdr, body),
            .release => self.writeReplyRaw(hdr.unique, 0, &.{}),
            .flush => self.writeReplyRaw(hdr.unique, 0, &.{}),
            .statfs => self.handleStatfs(hdr),
            .access => self.handleAccess(hdr, body),
            .interrupt => self.handleInterrupt(body),
            .destroy => {
                self.stopping.store(true, .release);
                self.cache.wakeAll();
                self.writeReplyRaw(hdr.unique, 0, &.{});
            },
            .getxattr, .listxattr => self.replyError(hdr.unique, proto.ENODATA),
            // Read-only filesystem: reject all mutating operations with EROFS
            .write,
            .setattr,
            .mkdir,
            .mknod,
            .symlink,
            .unlink,
            .rmdir,
            .rename,
            .rename2,
            .link,
            .create,
            .fallocate,
            .setxattr,
            .removexattr,
            .tmpfile,
            => self.replyError(hdr.unique, proto.EROFS),
            else => self.replyError(hdr.unique, proto.ENOSYS),
        }
    }

    fn handleInit(self: *FuseServer, hdr: *align(1) const proto.InHeader, body: []const u8) void {
        if (body.len < 16) {
            self.replyError(hdr.unique, proto.EINVAL);
            return;
        }
        const in: *align(1) const proto.InitIn = @ptrCast(body.ptr);
        const want_flags = in.flags & (proto.FUSE_ASYNC_READ |
            proto.FUSE_BIG_WRITES |
            proto.FUSE_DO_READDIRPLUS |
            proto.FUSE_READDIRPLUS_AUTO |
            proto.FUSE_PARALLEL_DIROPS |
            proto.FUSE_MAX_PAGES |
            proto.FUSE_CACHE_SYMLINKS |
            proto.FUSE_ABORT_ERROR);
        const out = proto.InitOut{
            .major = proto.FUSE_KERNEL_VERSION,
            .minor = @min(in.minor, proto.FUSE_KERNEL_MINOR_VERSION),
            .max_readahead = in.max_readahead,
            .flags = want_flags,
            .max_background = 32,
            .congestion_threshold = 24,
            .max_write = 131072,
            .time_gran = 1,
            .max_pages = 32, // 128 KiB reads
            .map_alignment = 0,
            .flags2 = 0,
            .max_stack_depth = 0,
            .unused = @splat(0),
        };
        self.replyStruct(hdr.unique, out);
    }

    fn handleLookup(self: *FuseServer, hdr: *align(1) const proto.InHeader, body: []const u8) void {
        const parent = self.getInode(hdr.nodeid) orelse {
            self.replyError(hdr.unique, proto.ENOENT);
            return;
        };
        if (parent.kind != .dir) {
            self.replyError(hdr.unique, proto.ENOTDIR);
            return;
        }
        const nul_idx = std.mem.indexOfScalar(u8, body, 0) orelse body.len;
        const name = body[0..nul_idx];
        const child_id = parent.child_map.get(name) orelse {
            self.replyError(hdr.unique, proto.ENOENT);
            return;
        };
        const child = self.inodes.items[child_id];
        _ = child.lookup_count.fetchAdd(1, .monotonic);
        self.replyStruct(hdr.unique, self.fillEntryOut(child));
    }

    fn handleForget(self: *FuseServer, hdr: *align(1) const proto.InHeader, body: []const u8) void {
        if (body.len < @sizeOf(proto.ForgetIn)) return;
        const fi: *align(1) const proto.ForgetIn = @ptrCast(body.ptr);
        if (self.getInode(hdr.nodeid)) |node| {
            _ = node.lookup_count.fetchSub(@min(fi.nlookup, node.lookup_count.load(.monotonic)), .monotonic);
        }
    }

    fn handleBatchForget(self: *FuseServer, body: []const u8) void {
        if (body.len < @sizeOf(proto.BatchForgetIn)) return;
        const bf: *align(1) const proto.BatchForgetIn = @ptrCast(body.ptr);
        var pos: usize = @sizeOf(proto.BatchForgetIn);
        var i: u32 = 0;
        while (i < bf.count and pos + @sizeOf(proto.ForgetOne) <= body.len) : (i += 1) {
            const fo: *align(1) const proto.ForgetOne = @ptrCast(body.ptr + pos);
            pos += @sizeOf(proto.ForgetOne);
            if (self.getInode(fo.nodeid)) |node| {
                _ = node.lookup_count.fetchSub(@min(fo.nlookup, node.lookup_count.load(.monotonic)), .monotonic);
            }
        }
    }

    fn handleGetattr(self: *FuseServer, hdr: *align(1) const proto.InHeader) void {
        const node = self.getInode(hdr.nodeid) orelse {
            self.replyError(hdr.unique, proto.ENOENT);
            return;
        };
        const out = proto.AttrOut{
            .attr_valid = 60,
            .attr_valid_nsec = 0,
            .dummy = 0,
            .attr = self.fillAttr(node),
        };
        self.replyStruct(hdr.unique, out);
    }

    fn handleReadlink(self: *FuseServer, hdr: *align(1) const proto.InHeader) void {
        const node = self.getInode(hdr.nodeid) orelse {
            self.replyError(hdr.unique, proto.ENOENT);
            return;
        };
        if (node.kind != .symlink) {
            self.replyError(hdr.unique, proto.EINVAL);
            return;
        }
        self.writeReplyRaw(hdr.unique, 0, node.symlink_target);
    }

    fn handleOpendir(self: *FuseServer, hdr: *align(1) const proto.InHeader) void {
        const node = self.getInode(hdr.nodeid) orelse {
            self.replyError(hdr.unique, proto.ENOENT);
            return;
        };
        if (node.kind != .dir) {
            self.replyError(hdr.unique, proto.ENOTDIR);
            return;
        }
        const out = proto.OpenOut{
            .fh = node.id,
            .open_flags = proto.FOPEN_CACHE_DIR,
            .backing_id = 0,
        };
        self.replyStruct(hdr.unique, out);
    }

    fn appendDirent(
        buf: *std.ArrayList(u8),
        allocator: std.mem.Allocator,
        max_size: usize,
        self: *FuseServer,
        node: *const Inode,
        name: []const u8,
        off: u64,
        plus: bool,
    ) !bool {
        const dtype: u32 = switch (node.kind) {
            .dir => proto.DT_DIR,
            .file => proto.DT_REG,
            .symlink => proto.DT_LNK,
        };
        const hdr_size: usize = if (plus) @sizeOf(proto.DirentPlusHeader) else @sizeOf(proto.DirentHeader);
        const rec_size = proto.recAlign(hdr_size + name.len);
        if (buf.items.len + rec_size > max_size) return false;

        const start = buf.items.len;
        try buf.appendNTimes(allocator, 0, rec_size);
        const dh = proto.DirentHeader{
            .ino = node.id,
            .off = off,
            .namelen = @intCast(name.len),
            .type = dtype,
        };
        if (plus) {
            const dph = proto.DirentPlusHeader{
                .entry_out = self.fillEntryOut(node),
                .dirent = dh,
            };
            @memcpy(buf.items[start .. start + @sizeOf(proto.DirentPlusHeader)], std.mem.asBytes(&dph));
        } else {
            @memcpy(buf.items[start .. start + @sizeOf(proto.DirentHeader)], std.mem.asBytes(&dh));
        }
        @memcpy(buf.items[start + hdr_size .. start + hdr_size + name.len], name);
        return true;
    }

    fn handleReaddir(self: *FuseServer, hdr: *align(1) const proto.InHeader, body: []const u8, plus: bool) void {
        if (body.len < @sizeOf(proto.ReadIn)) {
            self.replyError(hdr.unique, proto.EINVAL);
            return;
        }
        const dir = self.getInode(hdr.nodeid) orelse {
            self.replyError(hdr.unique, proto.ENOENT);
            return;
        };
        if (dir.kind != .dir) {
            self.replyError(hdr.unique, proto.ENOTDIR);
            return;
        }
        const ri: *align(1) const proto.ReadIn = @ptrCast(body.ptr);
        const max_size: usize = ri.size;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(self.allocator);

        var idx: u64 = ri.offset;
        if (idx == 0) {
            if (!(appendDirent(&out, self.allocator, max_size, self, dir, ".", 1, plus) catch false)) {
                self.writeReplyRaw(hdr.unique, 0, out.items);
                return;
            }
            idx = 1;
        }
        if (idx == 1) {
            const parent = self.inodes.items[dir.parent];
            if (!(appendDirent(&out, self.allocator, max_size, self, parent, "..", 2, plus) catch false)) {
                self.writeReplyRaw(hdr.unique, 0, out.items);
                return;
            }
            idx = 2;
        }
        while (idx - 2 < dir.children.items.len) {
            const child_id = dir.children.items[@intCast(idx - 2)];
            const child = self.inodes.items[child_id];
            const next_off = idx + 1;
            const ok = appendDirent(&out, self.allocator, max_size, self, child, child.name, next_off, plus) catch false;
            if (!ok) break;
            idx = next_off;
        }
        self.writeReplyRaw(hdr.unique, 0, out.items);
    }

    fn handleOpen(self: *FuseServer, hdr: *align(1) const proto.InHeader, body: []const u8) void {
        if (body.len < @sizeOf(proto.OpenIn)) {
            self.replyError(hdr.unique, proto.EINVAL);
            return;
        }
        const oi: *align(1) const proto.OpenIn = @ptrCast(body.ptr);
        const acc = oi.flags & @as(u32, @intCast(c.O_ACCMODE));
        if (acc == c.O_WRONLY or acc == c.O_RDWR) {
            self.replyError(hdr.unique, proto.EROFS);
            return;
        }
        const node = self.getInode(hdr.nodeid) orelse {
            self.replyError(hdr.unique, proto.ENOENT);
            return;
        };
        if (node.kind == .dir) {
            self.replyError(hdr.unique, proto.EISDIR);
            return;
        }
        const out = proto.OpenOut{
            .fh = node.id,
            .open_flags = if (node.has_size) proto.FOPEN_KEEP_CACHE else proto.FOPEN_DIRECT_IO,
            .backing_id = 0,
        };
        self.replyStruct(hdr.unique, out);
    }

    fn handleRead(self: *FuseServer, hdr: *align(1) const proto.InHeader, body: []const u8) void {
        if (body.len < @sizeOf(proto.ReadIn)) {
            self.replyError(hdr.unique, proto.EINVAL);
            return;
        }
        const ri: *align(1) const proto.ReadIn = @ptrCast(body.ptr);
        const node = self.getInode(hdr.nodeid) orelse {
            self.replyError(hdr.unique, proto.ENOENT);
            return;
        };
        const entry_idx = node.entry_index orelse {
            self.replyError(hdr.unique, proto.EINVAL);
            return;
        };
        if (node.has_size and ri.offset >= node.size) {
            self.writeReplyRaw(hdr.unique, 0, &.{});
            return;
        }
        const want: usize = if (node.has_size)
            @intCast(@min(@as(u64, ri.size), node.size - ri.offset))
        else
            @intCast(ri.size);
        const buf = self.allocator.alloc(u8, want) catch {
            self.replyError(hdr.unique, proto.EIO);
            return;
        };
        defer self.allocator.free(buf);

        var areq = ActiveReq{ .unique = hdr.unique };
        self.active_mu.lock();
        self.active_reqs.put(hdr.unique, &areq) catch {};
        self.active_mu.unlock();
        defer {
            self.active_mu.lock();
            _ = self.active_reqs.remove(hdr.unique);
            self.active_mu.unlock();
        }

        const n = self.cache.readAt(entry_idx, ri.offset, buf, &areq.cancelled) catch |err| {
            const errno_val: i32 = switch (err) {
                error.Cancelled => proto.EINTR,
                error.WrongPassword => proto.EACCES,
                else => proto.EIO,
            };
            self.replyError(hdr.unique, errno_val);
            return;
        };
        self.writeReplyRaw(hdr.unique, 0, buf[0..n]);
    }

    fn handleStatfs(self: *FuseServer, hdr: *align(1) const proto.InHeader) void {
        const blocks = (self.total_bytes + 4095) / 4096;
        const out = proto.StatfsOut{
            .st = .{
                .blocks = blocks,
                .bfree = 0,
                .bavail = 0,
                .files = self.total_files + self.inodes.items.len,
                .ffree = 0,
                .bsize = 4096,
                .namelen = 255,
                .frsize = 4096,
                .padding = 0,
                .spare = @splat(0),
            },
        };
        self.replyStruct(hdr.unique, out);
    }

    fn handleAccess(self: *FuseServer, hdr: *align(1) const proto.InHeader, body: []const u8) void {
        if (body.len < @sizeOf(proto.AccessIn)) {
            self.replyError(hdr.unique, proto.EINVAL);
            return;
        }
        const ai: *align(1) const proto.AccessIn = @ptrCast(body.ptr);
        if ((ai.mask & @as(u32, @intCast(c.W_OK))) != 0) {
            self.replyError(hdr.unique, proto.EROFS);
            return;
        }
        self.writeReplyRaw(hdr.unique, 0, &.{});
    }

    fn handleInterrupt(self: *FuseServer, body: []const u8) void {
        if (body.len < @sizeOf(proto.InterruptIn)) return;
        const ii: *align(1) const proto.InterruptIn = @ptrCast(body.ptr);
        self.active_mu.lock();
        if (self.active_reqs.get(ii.unique)) |areq| {
            areq.cancelled.store(true, .release);
        }
        self.active_mu.unlock();
        self.cache.wakeAll();
    }

    fn workerLoop(self: *FuseServer) void {
        while (true) {
            self.queue_mu.lock();
            while (self.queue.items.len == 0 and !self.stopping.load(.acquire)) {
                self.queue_cond.wait(&self.queue_mu);
            }
            if (self.stopping.load(.acquire) and self.queue.items.len == 0) {
                self.queue_mu.unlock();
                return;
            }
            const item = self.queue.orderedRemove(0);
            self.queue_mu.unlock();

            self.handleRequest(item.data);
            self.allocator.free(item.data);
        }
    }

    pub fn serve(self: *FuseServer) void {
        const nworkers = @max(@as(usize, 2), self.opts.num_workers);
        const threads = self.allocator.alloc(std.Thread, nworkers) catch return;
        defer self.allocator.free(threads);

        var spawned: usize = 0;
        for (threads) |*t| {
            t.* = std.Thread.spawn(.{}, workerLoop, .{self}) catch break;
            spawned += 1;
        }

        const read_buf_size: usize = 131072 + 4096;
        const read_buf = self.allocator.alloc(u8, read_buf_size) catch return;
        defer self.allocator.free(read_buf);

        var pfd = [_]c.struct_pollfd{
            .{ .fd = self.fuse_fd, .events = c.POLLIN, .revents = 0 },
        };

        while (!self.stopping.load(.acquire)) {
            const pr = c.poll(&pfd, 1, 1000);
            if (pr < 0) {
                if (std.c._errno().* == c.EINTR) continue;
                break;
            }
            if (pr == 0) {
                if (self.opts.idle_timeout_sec > 0) {
                    const now = sync.monotonicMs();
                    const idle_ms = now - self.last_activity_ms.load(.acquire);
                    if (idle_ms >= @as(i64, @intCast(self.opts.idle_timeout_sec * 1000))) {
                        fuse_mount.unmount(self.allocator, self.mountpoint, true) catch {};
                        self.stopping.store(true, .release);
                        break;
                    }
                }
                continue;
            }

            const n = c.read(self.fuse_fd, read_buf.ptr, read_buf.len);
            if (n < 0) {
                const e = std.c._errno().*;
                if (e == c.EINTR or e == c.EAGAIN) continue;
                if (e == c.ENODEV or e == c.ECONNABORTED) break;
                break;
            }
            if (n == 0) break;

            const req_copy = self.allocator.dupe(u8, read_buf[0..@intCast(n)]) catch continue;
            self.queue_mu.lock();
            self.queue.append(self.allocator, .{ .data = req_copy }) catch {
                self.allocator.free(req_copy);
            };
            self.queue_cond.signal();
            self.queue_mu.unlock();
        }

        self.stopping.store(true, .release);
        self.queue_mu.lock();
        self.queue_cond.broadcast();
        self.queue_mu.unlock();
        self.cache.wakeAll();

        for (threads[0..spawned]) |t| t.join();
    }
};

fn writevAll(fd: i32, iovs: []const std.posix.iovec_const, count: c_int) isize {
    const linux = std.os.linux;
    const rc = linux.writev(fd, @ptrCast(iovs.ptr), @intCast(count));
    return @bitCast(rc);
}
