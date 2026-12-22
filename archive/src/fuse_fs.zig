// Read-only archive filesystem served through libfuse3's low-level API.
//
// libfuse owns the kernel protocol, the fusermount3 mount, request decoding and the
// worker threads. This file owns the archive tree and the per-operation replies.
// Every mutating operation replies EROFS.

const std = @import("std");
const cache_mod = @import("cache.zig");
const safety = @import("safety.zig");
const sz = @import("sevenzip.zig");
const sync = @import("sync.zig");
const fuse_mount = @import("fuse_mount.zig");
const zutil = @import("zutil.zig");

const c = @import("c");

const S_IFDIR: u32 = 0o040000;
const S_IFREG: u32 = 0o100000;
const S_IFLNK: u32 = 0o120000;

const ATTR_TIMEOUT: f64 = 60.0;
const ENTRY_TIMEOUT: f64 = 60.0;

const NodeKind = enum { dir, file, symlink };

const Inode = struct {
    id: u64,
    parent: u64,
    name: [:0]u8, // basename, NUL-terminated for libfuse (empty for root)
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
};

/// Per-request state shared with the libfuse interrupt callback.
const ActiveReq = struct {
    cancelled: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    server: *FuseServer,
};

pub const ServerOptions = struct {
    idle_timeout_sec: u64 = 0, // 0 = no auto-unmount
    num_workers: usize = 8,
    cache_cap: u64 = safety.Limits.default_cache_cap,
    allow_dialog: bool = true,
};

pub const FuseServer = struct {
    allocator: std.mem.Allocator,
    session: ?*c.struct_fuse_session = null,
    mountpoint: []u8,
    uid: u32,
    gid: u32,
    now_sec: i64,
    inodes: std.ArrayList(*Inode) = .empty,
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
            .mountpoint = mp_dup,
            .uid = @intCast(c.getuid()),
            .gid = @intCast(c.getgid()),
            .now_sec = ts.tv_sec,
            .cache = cm,
            .opts = opts,
        };
        self.last_activity_ms.store(sync.monotonicMs(), .release);

        // Slot 0 unused so inode IDs == indices (root = FUSE_ROOT_ID = 1)
        const dummy = try self.createInode(0, "", .dir, 0o555 | S_IFDIR);
        try self.inodes.append(allocator, dummy);
        const root = try self.createInode(1, "", .dir, 0o555 | S_IFDIR);
        root.mtime_sec = self.now_sec;
        try self.inodes.append(allocator, root);

        // Populate directory tree from archive entries (ignoring unsafe paths!)
        try self.buildTree(archive);

        return self;
    }

    /// Creates the libfuse session and mounts it read-only at `mountpoint`
    /// (libfuse runs fusermount3 and receives the /dev/fuse fd).
    pub fn mount(self: *FuseServer, fsname: []const u8) !void {
        var args = c.struct_fuse_args{ .argc = 0, .argv = null, .allocated = 0 };
        defer c.fuse_opt_free_args(&args);

        const opts = try std.fmt.allocPrintSentinel(
            self.allocator,
            "ro,nosuid,nodev,subtype=md-archive,fsname={s}",
            .{fsname},
            0,
        );
        defer self.allocator.free(opts);
        const mp_z = try zutil.dupeZ(self.allocator, self.mountpoint);
        defer self.allocator.free(mp_z);

        if (c.fuse_opt_add_arg(&args, "md-archive") != 0) return error.OutOfMemory;
        if (c.fuse_opt_add_arg(&args, "-o") != 0) return error.OutOfMemory;
        if (c.fuse_opt_add_arg(&args, opts.ptr) != 0) return error.OutOfMemory;

        const ops = lowlevelOps();
        const se = c.fuse_session_new_fn(&args, &ops, @sizeOf(c.struct_fuse_lowlevel_ops), self) orelse
            return error.SessionFailed;
        errdefer c.fuse_session_destroy(se);

        if (c.fuse_session_mount(se, mp_z.ptr) != 0) return error.MountFailed;
        self.session = se;
    }

    pub fn deinit(self: *FuseServer) void {
        self.stopping.store(true, .release);
        // Destroy the session first: libfuse may still call the destroy op, which
        // touches the cache.
        if (self.session) |se| c.fuse_session_destroy(se);
        self.cache.deinit();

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
        c.fuse_loop_cfg_set_max_threads(cfg, @intCast(@max(@as(usize, 2), self.opts.num_workers)));

        var watchdog: ?std.Thread = null;
        if (self.opts.idle_timeout_sec > 0) {
            watchdog = std.Thread.spawn(.{}, idleWatchdog, .{self}) catch null;
        }

        _ = c.fuse_session_loop_mt(se, cfg);

        self.stopping.store(true, .release);
        self.cache.wakeAll();
        if (watchdog) |t| t.join();
    }

    fn touch(self: *FuseServer) void {
        self.last_activity_ms.store(sync.monotonicMs(), .release);
    }

    fn createInode(self: *FuseServer, parent: u64, name: []const u8, kind: NodeKind, mode: u32) !*Inode {
        const node = try self.allocator.create(Inode);
        node.* = .{
            .id = self.inodes.items.len,
            .parent = parent,
            .name = try zutil.dupeZ(self.allocator, name),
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

    fn fillStat(self: *const FuseServer, node: *const Inode) c.struct_stat {
        var st = std.mem.zeroes(c.struct_stat);
        const size: u64 = if (node.kind == .dir) 4096 else node.size;
        const sec: i64 = if (node.mtime_sec >= 0) node.mtime_sec else 0;
        const ts = c.struct_timespec{ .tv_sec = sec, .tv_nsec = @intCast(node.mtime_nsec) };
        st.st_ino = node.id;
        st.st_mode = node.mode;
        st.st_nlink = if (node.kind == .dir) @intCast(2 + node.children.items.len) else 1;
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

    fn getInode(self: *FuseServer, nodeid: u64) ?*Inode {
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
        const dir = self.getInode(ino) orelse return replyErr(req, ENOENT);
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
            if (!self.addDirent(req, buf, &used, child, child.name.ptr, next_off, plus)) break;
            idx = next_off;
        }
        replyBuf(req, buf[0..used]);
    }

    fn doRead(self: *FuseServer, req: c.fuse_req_t, ino: u64, size: usize, off: u64) void {
        const node = self.getInode(ino) orelse return replyErr(req, ENOENT);
        const entry_idx = node.entry_index orelse return replyErr(req, EINVAL);
        if (node.has_size and off >= node.size) return replyBuf(req, &.{});

        const want: usize = if (node.has_size)
            @intCast(@min(@as(u64, size), node.size - off))
        else
            size;
        const buf = self.allocator.alloc(u8, want) catch return replyErr(req, EIO);
        defer self.allocator.free(buf);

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
const EROFS: c_int = @intCast(c.EROFS);
const ENODATA: c_int = @intCast(c.ENODATA);

fn serverOf(req: c.fuse_req_t) *FuseServer {
    const s: *FuseServer = @ptrCast(@alignCast(c.fuse_req_userdata(req)));
    s.touch();
    return s;
}

fn replyErr(req: c.fuse_req_t, errno_val: c_int) void {
    _ = c.fuse_reply_err(req, errno_val);
}

const OpenBehaviour = struct {
    keep_cache: bool = false,
    direct_io: bool = false,
    cache_readdir: bool = false,
};

fn replyOpen(req: c.fuse_req_t, fh: u64, b: OpenBehaviour) void {
    _ = c.md_reply_open(req, fh, @intFromBool(b.keep_cache), @intFromBool(b.direct_io), @intFromBool(b.cache_readdir));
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
    const p = s.getInode(parent) orelse return replyErr(req, ENOENT);
    if (p.kind != .dir) return replyErr(req, ENOTDIR);
    const id = p.child_map.get(std.mem.span(name)) orelse return replyErr(req, ENOENT);
    const entry = s.entryParam(s.inodes.items[id]);
    _ = c.fuse_reply_entry(req, &entry);
}

fn opGetattr(req: c.fuse_req_t, ino: c.fuse_ino_t, fi: ?*c.struct_fuse_file_info) callconv(.c) void {
    _ = fi;
    const s = serverOf(req);
    const node = s.getInode(ino) orelse return replyErr(req, ENOENT);
    const st = s.fillStat(node);
    _ = c.fuse_reply_attr(req, &st, ATTR_TIMEOUT);
}

fn opReadlink(req: c.fuse_req_t, ino: c.fuse_ino_t) callconv(.c) void {
    const s = serverOf(req);
    const node = s.getInode(ino) orelse return replyErr(req, ENOENT);
    if (node.kind != .symlink) return replyErr(req, EINVAL);
    const target = zutil.dupeZ(s.allocator, node.symlink_target) catch return replyErr(req, EIO);
    defer s.allocator.free(target);
    _ = c.fuse_reply_readlink(req, target.ptr);
}

fn opOpendir(req: c.fuse_req_t, ino: c.fuse_ino_t, fi: ?*c.struct_fuse_file_info) callconv(.c) void {
    _ = fi;
    const s = serverOf(req);
    const node = s.getInode(ino) orelse return replyErr(req, ENOENT);
    if (node.kind != .dir) return replyErr(req, ENOTDIR);
    replyOpen(req, node.id, .{ .cache_readdir = true });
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
    const acc = @as(u32, @bitCast(c.md_open_flags(fi))) & @as(u32, @intCast(c.O_ACCMODE));
    if (acc == @as(u32, @intCast(c.O_WRONLY)) or acc == @as(u32, @intCast(c.O_RDWR))) {
        return replyErr(req, EROFS);
    }
    const node = s.getInode(ino) orelse return replyErr(req, ENOENT);
    if (node.kind == .dir) return replyErr(req, EISDIR);
    replyOpen(req, node.id, .{ .keep_cache = node.has_size, .direct_io = !node.has_size });
}

fn opRead(req: c.fuse_req_t, ino: c.fuse_ino_t, size: usize, off: c.off_t, fi: ?*c.struct_fuse_file_info) callconv(.c) void {
    _ = fi;
    if (off < 0) return replyErr(req, EINVAL);
    serverOf(req).doRead(req, ino, size, @intCast(off));
}

fn opRelease(req: c.fuse_req_t, ino: c.fuse_ino_t, fi: ?*c.struct_fuse_file_info) callconv(.c) void {
    _ = ino;
    _ = fi;
    _ = serverOf(req);
    replyErr(req, 0);
}

fn opReleasedir(req: c.fuse_req_t, ino: c.fuse_ino_t, fi: ?*c.struct_fuse_file_info) callconv(.c) void {
    opRelease(req, ino, fi);
}

fn opFlush(req: c.fuse_req_t, ino: c.fuse_ino_t, fi: ?*c.struct_fuse_file_info) callconv(.c) void {
    opRelease(req, ino, fi);
}

fn opStatfs(req: c.fuse_req_t, ino: c.fuse_ino_t) callconv(.c) void {
    _ = ino;
    const s = serverOf(req);
    var sv = std.mem.zeroes(c.struct_statvfs);
    sv.f_bsize = 4096;
    sv.f_frsize = 4096;
    sv.f_blocks = @intCast((s.total_bytes + 4095) / 4096);
    sv.f_files = @intCast(s.total_files + s.inodes.items.len);
    sv.f_namemax = 255;
    _ = c.fuse_reply_statfs(req, &sv);
}

fn opAccess(req: c.fuse_req_t, ino: c.fuse_ino_t, mask: c_int) callconv(.c) void {
    _ = ino;
    _ = serverOf(req);
    if ((mask & @as(c_int, @intCast(c.W_OK))) != 0) return replyErr(req, EROFS);
    replyErr(req, 0);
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

// Read-only filesystem: every mutating operation replies EROFS.
fn opWrite(req: c.fuse_req_t, ino: c.fuse_ino_t, buf: [*c]const u8, size: usize, off: c.off_t, fi: ?*c.struct_fuse_file_info) callconv(.c) void {
    _ = ino;
    _ = buf;
    _ = size;
    _ = off;
    _ = fi;
    replyErr(req, EROFS);
}

fn opSetattr(req: c.fuse_req_t, ino: c.fuse_ino_t, attr: [*c]c.struct_stat, to_set: c_int, fi: ?*c.struct_fuse_file_info) callconv(.c) void {
    _ = ino;
    _ = attr;
    _ = to_set;
    _ = fi;
    replyErr(req, EROFS);
}

fn opMkdir(req: c.fuse_req_t, parent: c.fuse_ino_t, name: [*c]const u8, mode: c.mode_t) callconv(.c) void {
    _ = parent;
    _ = name;
    _ = mode;
    replyErr(req, EROFS);
}

fn opMknod(req: c.fuse_req_t, parent: c.fuse_ino_t, name: [*c]const u8, mode: c.mode_t, rdev: c.dev_t) callconv(.c) void {
    _ = parent;
    _ = name;
    _ = mode;
    _ = rdev;
    replyErr(req, EROFS);
}

fn opSymlink(req: c.fuse_req_t, link: [*c]const u8, parent: c.fuse_ino_t, name: [*c]const u8) callconv(.c) void {
    _ = link;
    _ = parent;
    _ = name;
    replyErr(req, EROFS);
}

fn opUnlink(req: c.fuse_req_t, parent: c.fuse_ino_t, name: [*c]const u8) callconv(.c) void {
    _ = parent;
    _ = name;
    replyErr(req, EROFS);
}

fn opRmdir(req: c.fuse_req_t, parent: c.fuse_ino_t, name: [*c]const u8) callconv(.c) void {
    _ = parent;
    _ = name;
    replyErr(req, EROFS);
}

fn opRename(req: c.fuse_req_t, parent: c.fuse_ino_t, name: [*c]const u8, newparent: c.fuse_ino_t, newname: [*c]const u8, flags: c_uint) callconv(.c) void {
    _ = parent;
    _ = name;
    _ = newparent;
    _ = newname;
    _ = flags;
    replyErr(req, EROFS);
}

fn opLink(req: c.fuse_req_t, ino: c.fuse_ino_t, newparent: c.fuse_ino_t, newname: [*c]const u8) callconv(.c) void {
    _ = ino;
    _ = newparent;
    _ = newname;
    replyErr(req, EROFS);
}

fn opCreate(req: c.fuse_req_t, parent: c.fuse_ino_t, name: [*c]const u8, mode: c.mode_t, fi: ?*c.struct_fuse_file_info) callconv(.c) void {
    _ = parent;
    _ = name;
    _ = mode;
    _ = fi;
    replyErr(req, EROFS);
}

fn opFallocate(req: c.fuse_req_t, ino: c.fuse_ino_t, mode: c_int, offset: c.off_t, length: c.off_t, fi: ?*c.struct_fuse_file_info) callconv(.c) void {
    _ = ino;
    _ = mode;
    _ = offset;
    _ = length;
    _ = fi;
    replyErr(req, EROFS);
}

fn opSetxattr(req: c.fuse_req_t, ino: c.fuse_ino_t, name: [*c]const u8, value: [*c]const u8, size: usize, flags: c_int) callconv(.c) void {
    _ = ino;
    _ = name;
    _ = value;
    _ = size;
    _ = flags;
    replyErr(req, EROFS);
}

fn opRemovexattr(req: c.fuse_req_t, ino: c.fuse_ino_t, name: [*c]const u8) callconv(.c) void {
    _ = ino;
    _ = name;
    replyErr(req, EROFS);
}

fn opTmpfile(req: c.fuse_req_t, parent: c.fuse_ino_t, mode: c.mode_t, fi: ?*c.struct_fuse_file_info) callconv(.c) void {
    _ = parent;
    _ = mode;
    _ = fi;
    replyErr(req, EROFS);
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
    ops.release = opRelease;
    ops.releasedir = opReleasedir;
    ops.flush = opFlush;
    ops.statfs = opStatfs;
    ops.access = opAccess;
    ops.getxattr = opGetxattr;
    ops.listxattr = opListxattr;
    ops.write = opWrite;
    ops.setattr = opSetattr;
    ops.mkdir = opMkdir;
    ops.mknod = opMknod;
    ops.symlink = opSymlink;
    ops.unlink = opUnlink;
    ops.rmdir = opRmdir;
    ops.rename = opRename;
    ops.link = opLink;
    ops.create = opCreate;
    ops.fallocate = opFallocate;
    ops.setxattr = opSetxattr;
    ops.removexattr = opRemovexattr;
    ops.tmpfile = opTmpfile;
    return ops;
}

/// Unmounts lazily once no request has arrived for `idle_timeout_sec`. Lazy unmount
/// makes libfuse's loop see ENODEV and return; the exit call covers the rest.
fn idleWatchdog(self: *FuseServer) void {
    const limit_ms: i64 = @intCast(self.opts.idle_timeout_sec * 1000);
    while (!self.stopping.load(.acquire)) {
        var ts = c.struct_timespec{ .tv_sec = 0, .tv_nsec = 100_000_000 };
        _ = c.nanosleep(&ts, null);
        if (self.stopping.load(.acquire)) return;
        if (sync.monotonicMs() - self.last_activity_ms.load(.acquire) >= limit_ms) {
            fuse_mount.unmount(self.allocator, self.mountpoint, true) catch {};
            self.stopping.store(true, .release);
            if (self.session) |se| c.fuse_session_exit(se);
            return;
        }
    }
}
