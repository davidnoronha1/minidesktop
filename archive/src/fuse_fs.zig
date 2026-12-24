// Archive filesystem served through libfuse3's low-level API.
//
// libfuse owns the kernel protocol, the fusermount3 mount, request decoding and the
// worker threads. This file owns the archive tree and the per-operation replies.
// What changes the tree is in fuse_write.zig. An archive that can't be changed is mounted
// read-only, and the kernel refuses every change itself.

const std = @import("std");
const cache_mod = @import("cache.zig");
const Changes = @import("Changes.zig");
const fuse_write = @import("fuse_write.zig");
const safety = @import("safety.zig");
const sz = @import("sevenzip.zig");
const fuse_mount = @import("fuse_mount.zig");
const zutil = @import("zutil.zig");

const c = @import("c");

const S_IFDIR = std.os.linux.S.IFDIR;
const S_IFREG = std.os.linux.S.IFREG;
const S_IFLNK = std.os.linux.S.IFLNK;

const ATTR_TIMEOUT: f64 = 60.0;
const ENTRY_TIMEOUT: f64 = 60.0;

pub const Inode = struct {
    pub const Kind = enum { dir, file, symlink };

    id: u64,
    parent: u64,
    name: [:0]u8, // basename, NUL-terminated for libfuse (empty for root)
    kind: Kind,
    entry_index: ?u32 = null, // archive entry index for file/symlink
    has_entry: bool = false,
    created: bool = false, // since mounting
    removed: bool = false,
    staged: bool = false, // the contents are in Changes.dir
    retimed: bool = false,
    open_count: u32 = 0,
    writer_count: u32 = 0,
    size: u64 = 0,
    has_size: bool = true,
    mtime_sec: i64 = 0,
    mtime_nsec: u32 = 0,
    mode: u32 = 0,
    symlink_target: []u8 = &.{},
    children: std.ArrayList(u64) = .empty, // 0 where one was removed
    child_map: std.StringHashMap(u64),

    /// Sets the modification time to now.
    pub fn touch(self: *Inode) void {
        const now = std.Io.Timestamp.now(zutil.io, .real).nanoseconds;
        self.mtime_sec = @intCast(@divFloor(now, std.time.ns_per_s));
        self.mtime_nsec = @intCast(@mod(now, std.time.ns_per_s));
    }
};

/// Per-request state shared with the libfuse interrupt callback.
const ActiveReq = struct {
    cancelled: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    server: *FuseServer,
};

/// libfuse worker threads serving requests.
const max_threads = 8;

pub const ServerOptions = struct {
    idle_timeout_sec: u64, // 0 = no auto-unmount
    cache_cap: u64,
};

pub const FuseServer = struct {
    allocator: std.mem.Allocator,
    session: ?*c.struct_fuse_session = null,
    mountpoint: []u8,
    uid: u32,
    gid: u32,
    now_sec: i64,
    /// Guards the tree and the counts. Nodes stay allocated until the end.
    tree_lock: std.Io.Mutex = .init,
    inodes: std.ArrayList(*Inode) = .empty,
    /// The inode of each archive entry.
    entry_nodes: []u64,
    open_files: u32 = 0,
    archive: *const sz.Archive,
    /// Null if the archive is mounted read-only.
    changes: ?*Changes,
    cache: *cache_mod.CacheManager,
    opts: ServerOptions,
    stopping: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    last_activity_ms: std.atomic.Value(i64) = std.atomic.Value(i64).init(0),
    total_files: u64 = 0,
    total_bytes: u64 = 0,

    /// Builds the archive tree and cache. Does not mount; call `mount` next.
    pub fn init(
        allocator: std.mem.Allocator,
        archive: *const sz.Archive,
        mountpoint: []const u8,
        cache_dir: []const u8,
        initial_password: ?[]const u8,
        changes: ?*Changes,
        opts: ServerOptions,
    ) !*FuseServer {
        const self = try allocator.create(FuseServer);
        errdefer allocator.destroy(self);

        const cm = try cache_mod.CacheManager.init(
            allocator,
            archive,
            if (changes) |ch| ch.original_path else archive.path,
            cache_dir,
            opts.cache_cap,
            initial_password,
        );
        errdefer cm.deinit();

        const mp_dup = try allocator.dupe(u8, mountpoint);
        errdefer allocator.free(mp_dup);
        const entry_nodes = try allocator.alloc(u64, archive.entries.len);
        errdefer allocator.free(entry_nodes);
        @memset(entry_nodes, 0);

        self.* = .{
            .allocator = allocator,
            .mountpoint = mp_dup,
            .uid = @intCast(c.getuid()),
            .gid = @intCast(c.getgid()),
            .now_sec = std.Io.Timestamp.now(zutil.io, .real).toSeconds(),
            .entry_nodes = entry_nodes,
            .archive = archive,
            .changes = changes,
            .cache = cm,
            .opts = opts,
        };
        self.last_activity_ms.store(zutil.nowMs(), .release);

        // Slot 0 unused so inode IDs == indices (root = FUSE_ROOT_ID = 1)
        const dir_mode = self.dirMode();
        const dummy = try self.createInode(0, "", .dir, dir_mode);
        try self.inodes.append(allocator, dummy);
        const root = try self.createInode(1, "", .dir, dir_mode);
        root.mtime_sec = self.now_sec;
        try self.inodes.append(allocator, root);

        // Populate directory tree from archive entries (ignoring unsafe paths!)
        try self.buildTree(archive);

        // Entries that can't be shown would be lost or duplicated by saving.
        if (std.mem.indexOfScalar(u64, entry_nodes, 0) != null) self.changes = null;
        return self;
    }

    fn dirMode(self: *const FuseServer) u32 {
        return S_IFDIR | @as(u32, if (self.changes != null) 0o755 else 0o555);
    }

    pub fn lock(self: *FuseServer) void {
        self.tree_lock.lockUncancelable(zutil.io);
    }

    pub fn unlock(self: *FuseServer) void {
        self.tree_lock.unlock(zutil.io);
    }

    /// Creates the libfuse session and mounts it at `mountpoint`
    /// (libfuse runs fusermount3 and receives the /dev/fuse fd).
    pub fn mount(self: *FuseServer, fsname: []const u8) !void {
        var args = c.struct_fuse_args{ .argc = 0, .argv = null, .allocated = 0 };
        defer c.fuse_opt_free_args(&args);

        const name = try std.mem.replaceOwned(u8, self.allocator, fsname, ",", "\\,");
        defer self.allocator.free(name);
        const opts = try std.fmt.allocPrintSentinel(
            self.allocator,
            "{s}nosuid,nodev,subtype=md-archive,fsname={s}",
            .{ if (self.changes == null) "ro," else "", name },
            0,
        );
        defer self.allocator.free(opts);
        const mp_z = try self.allocator.dupeSentinel(u8, self.mountpoint, 0);
        defer self.allocator.free(mp_z);

        if (c.fuse_opt_add_arg(&args, "md-archive") != 0) return error.OutOfMemory;
        if (c.fuse_opt_add_arg(&args, "-o") != 0) return error.OutOfMemory;
        if (c.fuse_opt_add_arg(&args, opts.ptr) != 0) return error.OutOfMemory;

        const ops = lowlevelOps();
        const se = c.fuse_session_new_fn(&args, &ops, @sizeOf(c.struct_fuse_lowlevel_ops), self) orelse
            return error.SessionFailed;
        errdefer c.fuse_session_destroy(se);

        // Logging out ends the daemon with a signal; it still saves then.
        if (c.fuse_set_signal_handlers(se) != 0) return error.SessionFailed;
        if (c.fuse_session_mount(se, mp_z.ptr) != 0) return error.MountFailed;
        self.session = se;
    }

    pub fn deinit(self: *FuseServer) void {
        self.stopping.store(true, .release);
        // Destroy the session first: libfuse may still call the destroy op, which
        // touches the cache.
        if (self.session) |se| {
            c.fuse_remove_signal_handlers(se);
            c.fuse_session_destroy(se);
        }
        self.cache.deinit();
        self.allocator.free(self.entry_nodes);

        for (self.inodes.items) |node| {
            self.allocator.free(node.name);
            if (node.symlink_target.len > 0) self.allocator.free(node.symlink_target);
            node.children.deinit(self.allocator);
            node.child_map.deinit();
            self.allocator.destroy(node);
        }
        self.inodes.deinit(self.allocator);
        self.allocator.free(self.mountpoint);
        self.allocator.destroy(self);
    }

    /// Serves requests on libfuse's worker threads until the filesystem is unmounted,
    /// destroyed, or idle-timed out.
    pub fn serve(self: *FuseServer) void {
        const se = self.session orelse return;
        const cfg = c.fuse_loop_cfg_create() orelse return;
        defer c.fuse_loop_cfg_destroy(cfg);
        c.fuse_loop_cfg_set_max_threads(cfg, max_threads);

        var watchdog: ?std.Thread = null;
        if (self.opts.idle_timeout_sec > 0 or self.changes != null) {
            watchdog = std.Thread.spawn(.{}, watch, .{self}) catch null;
        }

        _ = c.fuse_session_loop_mt(se, cfg);
        // A signal ends the loop with the archive still mounted, and nobody to answer.
        c.fuse_session_unmount(se);

        self.stopping.store(true, .release);
        self.cache.wakeAll();
        if (watchdog) |t| t.join();
    }

    /// Saves what is left. The archive must be unmounted.
    pub fn saveAtExit(self: *FuseServer) void {
        fuse_write.saveLast(self);
    }

    pub fn createInode(self: *FuseServer, parent: u64, name: []const u8, kind: Inode.Kind, mode: u32) !*Inode {
        const node = try self.allocator.create(Inode);
        node.* = .{
            .id = self.inodes.items.len,
            .parent = parent,
            .name = try self.allocator.dupeSentinel(u8, name, 0),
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
        const node = try self.createInode(parent_id, name, .dir, self.dirMode());
        node.mtime_sec = mtime_sec;
        node.mtime_nsec = mtime_nsec;
        try self.inodes.append(self.allocator, node);
        const id = node.id;
        try parent.children.append(self.allocator, id);
        try parent.child_map.put(node.name, id);
        return id;
    }

    fn buildTree(self: *FuseServer, archive: *const sz.Archive) !void {
        const writable = self.changes != null;
        for (archive.entries, self.entry_nodes) |e, *entry_node| {
            if (e.unsafe_path) continue;
            if (e.path.len == 0) { // "./"
                entry_node.* = c.FUSE_ROOT_ID;
                continue;
            }
            // Enforce bomb sanity check on advertised size
            if (e.size > safety.Limits.max_single_entry_size) continue;

            var parent_id: u64 = 1;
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
                self.inodes.items[did].has_entry = true;
                if (self.inodes.items[did].kind == .dir) entry_node.* = did;
                continue;
            }

            const parent = self.inodes.items[parent_id];
            if (parent.child_map.get(prev) != null) continue; // skip duplicate path

            const kind: Inode.Kind = if (e.is_symlink) .symlink else .file;
            const mode: u32 = blk: {
                if (e.is_symlink) break :blk S_IFLNK | 0o777;
                if (e.has_posix_mode) {
                    if (writable) break :blk S_IFREG | (e.posix_mode & 0o777);
                    // Strip write bits (read-only mount!) and keep safe exec bit
                    const perms = (e.posix_mode & 0o555) | 0o444;
                    break :blk S_IFREG | perms;
                }
                break :blk S_IFREG | @as(u32, if (writable) 0o644 else 0o444);
            };

            const node = try self.createInode(parent_id, prev, kind, mode);
            node.entry_index = e.index;
            node.has_entry = true;
            // A link whose target is stored as the entry's data has no symlink_target here.
            node.size = if (e.symlink_target.len > 0) e.symlink_target.len else e.size;
            node.has_size = if (e.is_symlink) true else e.has_size;
            if (parent.kind == .dir) entry_node.* = node.id;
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

    fn fillStat(self: *const FuseServer, node: *const Inode) c.struct_stat {
        var st = std.mem.zeroes(c.struct_stat);
        const size: u64 = if (node.kind == .dir) 4096 else node.size;
        const sec: i64 = if (node.mtime_sec >= 0) node.mtime_sec else 0;
        const ts = c.struct_timespec{ .tv_sec = sec, .tv_nsec = @intCast(node.mtime_nsec) };
        st.st_ino = node.id;
        st.st_mode = node.mode;
        st.st_nlink = if (node.kind == .dir) @intCast(2 + node.child_map.count()) else 1;
        st.st_uid = self.uid;
        st.st_gid = self.gid;
        st.st_size = @intCast(size);
        st.st_blocks = @intCast((size + 511) / 512);
        st.st_blksize = 4096;
        st.st_atim = ts;
        st.st_mtim = ts;
        st.st_ctim = ts;
        return st;
    }

    fn entryParam(self: *const FuseServer, node: *const Inode) c.struct_fuse_entry_param {
        return .{
            .ino = node.id,
            .generation = 1,
            .attr = self.fillStat(node),
            .attr_timeout = ATTR_TIMEOUT,
            .entry_timeout = ENTRY_TIMEOUT,
        };
    }

    /// What the kernel is told about `node`, for callers without the lock.
    pub fn lockedEntry(self: *FuseServer, node: *const Inode) c.struct_fuse_entry_param {
        self.lock();
        defer self.unlock();
        return self.entryParam(node);
    }

    fn hasOpenFiles(self: *FuseServer) bool {
        self.lock();
        defer self.unlock();
        return self.open_files > 0;
    }

    pub fn getInode(self: *FuseServer, nodeid: u64) ?*Inode {
        self.lock();
        defer self.unlock();
        return self.nodeLocked(nodeid);
    }

    /// The same for callers that hold the lock.
    pub fn nodeLocked(self: *FuseServer, nodeid: u64) ?*Inode {
        if (nodeid == 0 or nodeid >= self.inodes.items.len) return null;
        return self.inodes.items[nodeid];
    }

    /// Appends one directory entry to `buf[used.*..]` if it fits. Returns false when full.
    fn addDirent(
        self: *FuseServer,
        req: c.fuse_req_t,
        buf: []u8,
        used: *usize,
        node: *const Inode,
        name: [*:0]const u8,
        next_off: u64,
        plus: bool,
    ) bool {
        var entry = self.entryParam(node);
        var st = self.fillStat(node);
        // Probe the record size with a NULL buffer, then write it if it fits.
        const need = if (plus)
            c.fuse_add_direntry_plus(req, null, 0, name, &entry, @intCast(next_off))
        else
            c.fuse_add_direntry(req, null, 0, name, &st, @intCast(next_off));
        if (used.* + need > buf.len) return false;
        const dst = buf[used.*..];
        if (plus) {
            _ = c.fuse_add_direntry_plus(req, dst.ptr, dst.len, name, &entry, @intCast(next_off));
        } else {
            _ = c.fuse_add_direntry(req, dst.ptr, dst.len, name, &st, @intCast(next_off));
        }
        used.* += need;
        return true;
    }

    fn doReaddir(self: *FuseServer, req: c.fuse_req_t, ino: u64, size: usize, off: u64, plus: bool) void {
        self.lock();
        defer self.unlock();
        const dir = self.nodeLocked(ino) orelse return replyErr(req, ENOENT);
        if (dir.kind != .dir) return replyErr(req, ENOTDIR);

        const buf = self.allocator.alloc(u8, size) catch return replyErr(req, EIO);
        defer self.allocator.free(buf);
        var used: usize = 0;

        var idx: u64 = off;
        if (idx == 0) {
            if (!self.addDirent(req, buf, &used, dir, ".", 1, plus)) return replyBuf(req, buf[0..used]);
            idx = 1;
        }
        if (idx == 1) {
            const parent = self.inodes.items[dir.parent];
            if (!self.addDirent(req, buf, &used, parent, "..", 2, plus)) return replyBuf(req, buf[0..used]);
            idx = 2;
        }
        while (idx - 2 < dir.children.items.len) {
            const child = self.inodes.items[dir.children.items[@intCast(idx - 2)]];
            const next_off = idx + 1;
            if (child.id == 0) { // removed
                idx = next_off;
                continue;
            }
            if (!self.addDirent(req, buf, &used, child, child.name.ptr, next_off, plus)) break;
            idx = next_off;
        }
        replyBuf(req, buf[0..used]);
    }

    fn doRead(self: *FuseServer, req: c.fuse_req_t, ino: u64, size: usize, off: u64) void {
        const node = self.getInode(ino) orelse return replyErr(req, ENOENT);
        self.lock();
        const staged = node.staged;
        const node_size = node.size;
        self.unlock();
        if (node.has_size and off >= node_size) return replyBuf(req, &.{});

        const want: usize = if (node.has_size)
            @intCast(@min(@as(u64, size), node_size - off))
        else
            size;
        const buf = self.allocator.alloc(u8, want) catch return replyErr(req, EIO);
        defer self.allocator.free(buf);

        if (staged) {
            const file = self.changes.?.dir.openFile(zutil.io, Changes.fileName(node.id).slice(), .{}) catch return replyErr(req, EIO);
            defer file.close(zutil.io);
            const n = file.readPositionalAll(zutil.io, buf, off) catch return replyErr(req, EIO);
            return replyBuf(req, buf[0..n]);
        }
        const entry_idx = node.entry_index orelse return replyErr(req, EINVAL);

        var areq = ActiveReq{ .server = self };
        // Unregister before replying: the reply frees the request.
        c.fuse_req_interrupt_func(req, onInterrupt, &areq);
        const result = self.cache.readAt(entry_idx, off, buf, &areq.cancelled);
        c.fuse_req_interrupt_func(req, null, null);

        const n = result catch |err| {
            const errno_val: c_int = switch (err) {
                error.Cancelled => EINTR,
                error.WrongPassword => EACCES,
                else => EIO,
            };
            return replyErr(req, errno_val);
        };
        replyBuf(req, buf[0..n]);
    }
};

// ---------------------------------------------------------------------------
// libfuse callbacks. Each recovers the server from the request's userdata.
// ---------------------------------------------------------------------------

const ENOENT: c_int = @intCast(c.ENOENT);
const ENOTDIR: c_int = @intCast(c.ENOTDIR);
const EISDIR: c_int = @intCast(c.EISDIR);
const EINVAL: c_int = @intCast(c.EINVAL);
const EIO: c_int = @intCast(c.EIO);
const EINTR: c_int = @intCast(c.EINTR);
const EACCES: c_int = @intCast(c.EACCES);
const ENODATA: c_int = @intCast(c.ENODATA);

pub fn serverOf(req: c.fuse_req_t) *FuseServer {
    const s: *FuseServer = @ptrCast(@alignCast(c.fuse_req_userdata(req)));
    s.last_activity_ms.store(zutil.nowMs(), .release);
    return s;
}

fn replyErr(req: c.fuse_req_t, errno_val: c_int) void {
    _ = c.fuse_reply_err(req, errno_val);
}

fn replyBuf(req: c.fuse_req_t, data: []const u8) void {
    _ = c.fuse_reply_buf(req, if (data.len > 0) data.ptr else null, data.len);
}

fn onInterrupt(req: c.fuse_req_t, data: ?*anyopaque) callconv(.c) void {
    _ = req;
    const areq: *ActiveReq = @ptrCast(@alignCast(data.?));
    areq.cancelled.store(true, .release);
    areq.server.cache.wakeAll();
}

fn opDestroy(userdata: ?*anyopaque) callconv(.c) void {
    const s: *FuseServer = @ptrCast(@alignCast(userdata.?));
    s.stopping.store(true, .release);
    s.cache.wakeAll();
}

fn opLookup(req: c.fuse_req_t, parent: c.fuse_ino_t, name: [*c]const u8) callconv(.c) void {
    const s = serverOf(req);
    s.lock();
    defer s.unlock();
    const p = s.nodeLocked(parent) orelse return replyErr(req, ENOENT);
    if (p.kind != .dir) return replyErr(req, ENOTDIR);
    const id = p.child_map.get(std.mem.span(name)) orelse return replyErr(req, ENOENT);
    const entry = s.entryParam(s.inodes.items[id]);
    _ = c.fuse_reply_entry(req, &entry);
}

fn opGetattr(req: c.fuse_req_t, ino: c.fuse_ino_t, fi: ?*c.struct_fuse_file_info) callconv(.c) void {
    _ = fi;
    const s = serverOf(req);
    const node = s.getInode(ino) orelse return replyErr(req, ENOENT);
    const entry = s.lockedEntry(node);
    _ = c.fuse_reply_attr(req, &entry.attr, ATTR_TIMEOUT);
}

fn opReadlink(req: c.fuse_req_t, ino: c.fuse_ino_t) callconv(.c) void {
    const s = serverOf(req);
    const node = s.getInode(ino) orelse return replyErr(req, ENOENT);
    if (node.kind != .symlink) return replyErr(req, EINVAL);
    var buf: [std.fs.max_path_bytes:0]u8 = undefined;
    const len = if (node.symlink_target.len == 0)
        s.cache.readAt(node.entry_index.?, 0, buf[0..@min(buf.len, node.size)], null) catch return replyErr(req, EIO)
    else blk: {
        if (node.symlink_target.len > buf.len) return replyErr(req, EIO);
        @memcpy(buf[0..node.symlink_target.len], node.symlink_target);
        break :blk node.symlink_target.len;
    };
    buf[len] = 0;
    _ = c.fuse_reply_readlink(req, &buf);
}

fn opOpendir(req: c.fuse_req_t, ino: c.fuse_ino_t, fi: ?*c.struct_fuse_file_info) callconv(.c) void {
    _ = fi;
    const s = serverOf(req);
    const node = s.getInode(ino) orelse return replyErr(req, ENOENT);
    if (node.kind != .dir) return replyErr(req, ENOTDIR);
    _ = c.md_reply_open(req, node.id, 0, 0, 1);
}

fn opReaddir(req: c.fuse_req_t, ino: c.fuse_ino_t, size: usize, off: c.off_t, fi: ?*c.struct_fuse_file_info) callconv(.c) void {
    _ = fi;
    serverOf(req).doReaddir(req, ino, size, @intCast(off), false);
}

fn opReaddirplus(req: c.fuse_req_t, ino: c.fuse_ino_t, size: usize, off: c.off_t, fi: ?*c.struct_fuse_file_info) callconv(.c) void {
    _ = fi;
    serverOf(req).doReaddir(req, ino, size, @intCast(off), true);
}

fn opOpen(req: c.fuse_req_t, ino: c.fuse_ino_t, fi: ?*c.struct_fuse_file_info) callconv(.c) void {
    const s = serverOf(req);
    const node = s.getInode(ino) orelse return replyErr(req, ENOENT);
    if (node.kind == .dir) return replyErr(req, EISDIR);
    const flags = c.md_open_flags(fi);
    if (flags & c.O_TRUNC != 0) {
        const errno_val = fuse_write.truncate(s, node);
        if (errno_val != 0) return replyErr(req, errno_val);
    }
    countOpen(s, node, flags, 1);
    _ = c.md_reply_open(req, node.id, @intFromBool(node.has_size), @intFromBool(!node.has_size), 0);
}

fn opRead(req: c.fuse_req_t, ino: c.fuse_ino_t, size: usize, off: c.off_t, fi: ?*c.struct_fuse_file_info) callconv(.c) void {
    _ = fi;
    if (off < 0) return replyErr(req, EINVAL);
    serverOf(req).doRead(req, ino, size, @intCast(off));
}

/// Adds `by` to the counts of open files. A removed file goes once nobody has it open.
fn countOpen(s: *FuseServer, node: *Inode, flags: c_int, by: i2) void {
    s.lock();
    defer s.unlock();
    s.open_files = @intCast(@as(i64, s.open_files) + by);
    node.open_count = @intCast(@as(i64, node.open_count) + by);
    if (flags & c.O_ACCMODE != c.O_RDONLY) node.writer_count = @intCast(@as(i64, node.writer_count) + by);
    if (node.removed and node.open_count == 0) fuse_write.dropContents(s, node);
}

fn opReleaseFile(req: c.fuse_req_t, ino: c.fuse_ino_t, fi: ?*c.struct_fuse_file_info) callconv(.c) void {
    const s = serverOf(req);
    if (s.getInode(ino)) |node| countOpen(s, node, c.md_open_flags(fi), -1);
    replyErr(req, 0);
}

fn opRelease(req: c.fuse_req_t, ino: c.fuse_ino_t, fi: ?*c.struct_fuse_file_info) callconv(.c) void {
    _ = ino;
    _ = fi;
    _ = serverOf(req);
    replyErr(req, 0);
}

fn opStatfs(req: c.fuse_req_t, ino: c.fuse_ino_t) callconv(.c) void {
    _ = ino;
    const s = serverOf(req);
    var sv = std.mem.zeroes(c.struct_statvfs);
    if (s.changes) |changes| {
        // The room for new files, which are first written there.
        if (c.fstatvfs(changes.dir.handle, &sv) != 0) return replyErr(req, EIO);
        _ = c.fuse_reply_statfs(req, &sv);
        return;
    }
    sv.f_bsize = 4096;
    sv.f_frsize = 4096;
    sv.f_blocks = @intCast((s.total_bytes + 4095) / 4096);
    sv.f_files = @intCast(s.total_files + s.inodes.items.len);
    sv.f_namemax = 255;
    _ = c.fuse_reply_statfs(req, &sv);
}

fn opGetxattr(req: c.fuse_req_t, ino: c.fuse_ino_t, name: [*c]const u8, size: usize) callconv(.c) void {
    _ = ino;
    _ = name;
    _ = size;
    replyErr(req, ENODATA);
}

fn opListxattr(req: c.fuse_req_t, ino: c.fuse_ino_t, size: usize) callconv(.c) void {
    _ = ino;
    // No extended attributes: an empty list, not an error. A size probe asks for the
    // length (fuse_reply_xattr); a data request gets zero bytes (fuse_reply_buf).
    if (size == 0) {
        _ = c.fuse_reply_xattr(req, 0);
    } else {
        replyBuf(req, &.{});
    }
}

fn lowlevelOps() c.struct_fuse_lowlevel_ops {
    var ops = std.mem.zeroes(c.struct_fuse_lowlevel_ops);
    ops.destroy = opDestroy;
    ops.lookup = opLookup;
    ops.getattr = opGetattr;
    ops.readlink = opReadlink;
    ops.opendir = opOpendir;
    ops.readdir = opReaddir;
    ops.readdirplus = opReaddirplus;
    ops.open = opOpen;
    ops.read = opRead;
    ops.release = opReleaseFile;
    ops.releasedir = opRelease;
    ops.flush = opRelease;
    ops.statfs = opStatfs;
    ops.getxattr = opGetxattr;
    ops.listxattr = opListxattr;
    fuse_write.addOps(&ops);
    return ops;
}

/// Saves changes, and unmounts lazily once no request has arrived for `idle_timeout_sec` and no
/// file is open. Lazy unmount makes libfuse's loop see ENODEV and return; the exit call covers
/// the rest.
fn watch(self: *FuseServer) void {
    const limit_ms: i64 = @intCast(self.opts.idle_timeout_sec * 1000);
    while (!self.stopping.load(.acquire)) {
        zutil.sleepMs(100);
        if (self.stopping.load(.acquire)) return;
        fuse_write.saveIfDue(self);
        if (limit_ms == 0 or self.hasOpenFiles()) continue;
        if (zutil.nowMs() - self.last_activity_ms.load(.acquire) >= limit_ms) {
            fuse_mount.unmount(self.allocator, self.mountpoint, true) catch {};
            self.stopping.store(true, .release);
            if (self.session) |se| c.fuse_session_exit(se);
            return;
        }
    }
}
