// Streaming tmpfs cache & solid-block extraction coordinator.
//
// Each non-solid entry opens its own 7-Zip handle on a worker thread so concurrent
// reads of distinct entries run in parallel.
// Solid blocks (e.g. solid .7z, chained .tar.gz/.tar.xz/.tar.bz2/.tar.zst) run
// a single sequential extraction pass per block and keep decoded neighbours cached
// for fast sequential / thumbnail access.

const std = @import("std");
const zutil = @import("zutil.zig");
const sz = @import("sevenzip.zig");
const safety = @import("safety.zig");
const sync = @import("sync.zig");
const dialog = @import("dialog.zig");

const c = @import("c");

pub const EntryState = enum(u8) {
    idle,
    decoding,
    complete,
    failed,
};

const EntrySlot = struct {
    mu: sync.Mutex = .{},
    cond: sync.Cond = .{},
    state: EntryState = .idle,
    fd: i32 = -1,
    bytes_written: u64 = 0,
    cached_size: u64 = 0, // accounted in total_cache_bytes
    last_access_ms: i64 = 0,
    active_readers: u32 = 0,
    err_code: ?sz.ExtractError = null,
    is_solid: bool = false,
    block_index: u32 = 0,
    expected_size: u64 = 0,
    is_encrypted: bool = false,
};

const BlockState = struct {
    mu: sync.Mutex = .{},
    cond: sync.Cond = .{},
    running: bool = false,
    max_target_index: u32 = 0,
    cancel_flag: i32 = 0,
};

pub const CacheManager = struct {
    allocator: std.mem.Allocator,
    archive_path: []u8,
    forced_format: ?[]u8,
    cache_dir: []u8,
    cache_cap: u64,
    slots: []EntrySlot,
    blocks: std.AutoHashMap(u32, *BlockState),
    blocks_mu: sync.Mutex = .{},
    evict_mu: sync.Mutex = .{},
    total_cache_bytes: u64 = 0,
    pw_mu: sync.Mutex = .{},
    cached_password: [1024]u8 = std.mem.zeroes([1024]u8),
    has_cached_password: bool = false,
    pw_failed_once: bool = false,
    allow_dialog: bool = true,
    is_chained_tar: bool = false,
    shutting_down: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    workers_mu: sync.Mutex = .{},
    workers: std.ArrayList(std.Thread) = .empty,
    // Stats for tests/diagnostics
    stat_decoder_starts: std.atomic.Value(u64) = std.atomic.Value(u64).init(0),
    stat_evictions: std.atomic.Value(u64) = std.atomic.Value(u64).init(0),

    pub fn init(
        allocator: std.mem.Allocator,
        archive: *const sz.Archive,
        cache_dir: []const u8,
        cache_cap: u64,
        initial_password: ?[]const u8,
        allow_dialog: bool,
    ) !*CacheManager {
        try mkdirRecursive(cache_dir);

        const self = try allocator.create(CacheManager);
        errdefer allocator.destroy(self);

        const entries = archive.entries();
        const slots = try allocator.alloc(EntrySlot, entries.len);
        errdefer allocator.free(slots);

        for (entries, 0..) |e, i| {
            slots[i] = .{
                .is_solid = e.is_solid or archive.is_chained_tar,
                .block_index = if (archive.is_chained_tar) 0 else e.block_index,
                .expected_size = e.size,
                .is_encrypted = e.is_encrypted,
            };
            slots[i].mu.init();
            slots[i].cond.init();
        }

        const path_dup = try allocator.dupe(u8, archive.path);
        errdefer allocator.free(path_dup);
        const dir_dup = try allocator.dupe(u8, cache_dir);
        errdefer allocator.free(dir_dup);

        self.* = .{
            .allocator = allocator,
            .archive_path = path_dup,
            .forced_format = null,
            .cache_dir = dir_dup,
            .cache_cap = cache_cap,
            .slots = slots,
            .blocks = std.AutoHashMap(u32, *BlockState).init(allocator),
            .allow_dialog = allow_dialog,
            .is_chained_tar = archive.is_chained_tar,
        };
        self.blocks_mu.init();
        self.evict_mu.init();
        self.pw_mu.init();
        self.workers_mu.init();

        if (initial_password) |pw| {
            const n = @min(pw.len, self.cached_password.len - 1);
            @memcpy(self.cached_password[0..n], pw[0..n]);
            self.cached_password[n] = 0;
            self.has_cached_password = true;
        }

        return self;
    }

    pub fn deinit(self: *CacheManager) void {
        self.shutting_down.store(true, .release);

        // Cancel all running solid blocks and wake waiting readers
        self.blocks_mu.lock();
        var bit = self.blocks.valueIterator();
        while (bit.next()) |bp| {
            @atomicStore(i32, &bp.*.cancel_flag, 1, .release);
        }
        self.blocks_mu.unlock();

        for (self.slots) |*s| {
            s.mu.lock();
            s.cond.broadcast();
            s.mu.unlock();
        }

        // Join all worker threads
        self.workers_mu.lock();
        const threads = self.workers.toOwnedSlice(self.allocator) catch &[_]std.Thread{};
        self.workers_mu.unlock();
        for (threads) |t| t.join();
        if (threads.len > 0) self.allocator.free(threads);

        // Close & unlink cache files and destroy mutexes/conds
        for (self.slots, 0..) |*s, i| {
            if (s.fd >= 0) {
                _ = c.close(s.fd);
                s.fd = -1;
            }
            self.unlinkSlotFile(@intCast(i));
            s.cond.deinit();
            s.mu.deinit();
        }
        self.allocator.free(self.slots);

        var bit2 = self.blocks.valueIterator();
        while (bit2.next()) |bp| {
            bp.*.cond.deinit();
            bp.*.mu.deinit();
            self.allocator.destroy(bp.*);
        }
        self.blocks.deinit();

        // Remove cache dir (best effort)
        if (zutil.dupeZ(self.allocator, self.cache_dir)) |dz| {
            _ = c.rmdir(dz.ptr);
            self.allocator.free(dz);
        } else |_| {}

        // Zero cached password in memory
        std.crypto.secureZero(u8, &self.cached_password);
        self.has_cached_password = false;

        self.workers_mu.deinit();
        self.pw_mu.deinit();
        self.evict_mu.deinit();
        self.blocks_mu.deinit();

        if (self.forced_format) |ff| self.allocator.free(ff);
        self.allocator.free(self.cache_dir);
        self.allocator.free(self.archive_path);
        self.allocator.destroy(self);
    }

    fn slotPath(self: *CacheManager, index: u32, buf: []u8) ![:0]u8 {
        return std.fmt.bufPrintSentinel(buf, "{s}/{d}", .{ self.cache_dir, index }, 0);
    }

    fn unlinkSlotFile(self: *CacheManager, index: u32) void {
        var buf: [4096]u8 = undefined;
        const p = self.slotPath(index, &buf) catch return;
        _ = c.unlink(p.ptr);
    }

    fn openSlotFile(self: *CacheManager, index: u32) !i32 {
        var buf: [4096]u8 = undefined;
        const p = try self.slotPath(index, &buf);
        const fd = c.open(p.ptr, c.O_RDWR | c.O_CREAT | c.O_TRUNC | c.O_CLOEXEC, @as(c_uint, 0o600));
        if (fd < 0) return error.IoError;
        return fd;
    }

    fn accountBytes(self: *CacheManager, slot_idx: u32, add_bytes: u64) void {
        self.evict_mu.lock();
        defer self.evict_mu.unlock();
        self.total_cache_bytes += add_bytes;
        if (self.total_cache_bytes <= self.cache_cap) return;

        // LRU eviction of complete/failed idle entries (never evict active readers or decoding entries)
        while (self.total_cache_bytes > self.cache_cap) {
            var victim: ?usize = null;
            var oldest: i64 = std.math.maxInt(i64);
            for (self.slots, 0..) |*s, i| {
                if (i == slot_idx) continue;
                s.mu.lock();
                const evictable = (s.state == .complete or s.state == .failed) and
                    s.active_readers == 0 and s.fd >= 0;
                const ts = s.last_access_ms;
                s.mu.unlock();
                if (evictable and ts < oldest) {
                    oldest = ts;
                    victim = i;
                }
            }
            const vi = victim orelse break;
            const vs = &self.slots[vi];
            vs.mu.lock();
            if ((vs.state == .complete or vs.state == .failed) and vs.active_readers == 0 and vs.fd >= 0) {
                const freed = vs.cached_size;
                _ = c.close(vs.fd);
                vs.fd = -1;
                vs.cached_size = 0;
                vs.bytes_written = 0;
                vs.state = .idle;
                vs.err_code = null;
                vs.mu.unlock();
                self.unlinkSlotFile(@intCast(vi));
                if (self.total_cache_bytes >= freed) {
                    self.total_cache_bytes -= freed;
                } else {
                    self.total_cache_bytes = 0;
                }
                _ = self.stat_evictions.fetchAdd(1, .monotonic);
            } else {
                vs.mu.unlock();
                break;
            }
        }
    }

    fn passwordProviderFn(ctx: ?*anyopaque, out_buf: []u8) sz.PasswordStatus {
        const self: *CacheManager = @ptrCast(@alignCast(ctx.?));
        self.pw_mu.lock();
        defer self.pw_mu.unlock();

        if (self.has_cached_password and !self.pw_failed_once) {
            const len = std.mem.indexOfScalar(u8, &self.cached_password, 0) orelse self.cached_password.len;
            const take = @min(len, out_buf.len -| 1);
            @memcpy(out_buf[0..take], self.cached_password[0..take]);
            out_buf[take] = 0;
            return .provided;
        }
        if (!self.allow_dialog) return .unavailable;

        const title = if (self.pw_failed_once)
            "Wrong password — try again"
        else
            "Archive password required";
        const status = dialog.askPassword(self.allocator, title, out_buf);
        if (status == .provided) {
            const len = std.mem.indexOfScalar(u8, out_buf, 0) orelse out_buf.len;
            const take = @min(len, self.cached_password.len - 1);
            @memcpy(self.cached_password[0..take], out_buf[0..take]);
            self.cached_password[take] = 0;
            self.has_cached_password = true;
            self.pw_failed_once = false;
        }
        return status;
    }

    fn getBlockState(self: *CacheManager, block_index: u32) !*BlockState {
        self.blocks_mu.lock();
        defer self.blocks_mu.unlock();
        if (self.blocks.get(block_index)) |bs| return bs;
        const bs = try self.allocator.create(BlockState);
        bs.* = .{};
        bs.mu.init();
        bs.cond.init();
        try self.blocks.put(block_index, bs);
        return bs;
    }

    fn trackWorker(self: *CacheManager, thread: std.Thread) void {
        self.workers_mu.lock();
        defer self.workers_mu.unlock();
        self.workers.append(self.allocator, thread) catch {
            thread.detach();
        };
    }

    const WorkerJob = struct {
        cache: *CacheManager,
        indices: []u32,
        is_solid_block: bool,
        block_state: ?*BlockState,
        target_index: u32,
    };

    const ExtractState = struct {
        cache: *CacheManager,
        job: *WorkerJob,
        cur_open_index: ?u32 = null,
        cur_fd: i32 = -1,
    };

    fn onExtractData(ctx: ?*anyopaque, item_idx: u32, data: []const u8) bool {
        const es: *ExtractState = @ptrCast(@alignCast(ctx.?));
        const cache = es.cache;
        if (cache.shutting_down.load(.acquire)) return false;
        if (item_idx >= cache.slots.len) return true;
        const slot = &cache.slots[item_idx];

        slot.mu.lock();
        // If already complete (from earlier pass), skip rewriting
        if (slot.state == .complete and slot.fd >= 0) {
            slot.mu.unlock();
            return true;
        }
        if (slot.fd < 0) {
            const fd = cache.openSlotFile(item_idx) catch {
                slot.state = .failed;
                slot.err_code = error.IoError;
                slot.cond.broadcast();
                slot.mu.unlock();
                return false;
            };
            slot.fd = fd;
            slot.bytes_written = 0;
            slot.cached_size = 0;
            slot.state = .decoding;
        }
        const fd = slot.fd;
        var pos = slot.bytes_written;
        slot.mu.unlock();

        // Stream directly to tmpfs cache file via pwrite
        var written_total: usize = 0;
        while (written_total < data.len) {
            const chunk = data[written_total..];
            const n = c.pwrite(fd, chunk.ptr, chunk.len, @intCast(pos));
            if (n < 0) {
                if (std.c._errno().* == c.EINTR) continue;
                slot.mu.lock();
                slot.state = .failed;
                slot.err_code = error.IoError;
                slot.cond.broadcast();
                slot.mu.unlock();
                return false;
            }
            const u: usize = @intCast(n);
            pos += u;
            written_total += u;
        }

        // Immediately publish new bytes and wake waiting FUSE readers!
        slot.mu.lock();
        slot.bytes_written = pos;
        slot.cached_size += data.len;
        slot.last_access_ms = sync.monotonicMs();
        slot.cond.broadcast();
        slot.mu.unlock();

        cache.accountBytes(item_idx, data.len);
        return true;
    }

    fn onExtractDone(ctx: ?*anyopaque, item_idx: u32, op_res: i32) bool {
        const es: *ExtractState = @ptrCast(@alignCast(ctx.?));
        const cache = es.cache;
        if (item_idx >= cache.slots.len) return true;
        const slot = &cache.slots[item_idx];

        slot.mu.lock();
        if (slot.fd < 0 and op_res == sz.c.MD7Z_OP_OK) {
            // Empty (0-byte) file: create empty cache file so future reads know it's complete.
            if (cache.openSlotFile(item_idx)) |fd| {
                slot.fd = fd;
            } else |_| {}
        }
        if (op_res == sz.c.MD7Z_OP_OK) {
            slot.state = .complete;
            slot.err_code = null;
        } else if (op_res == sz.c.MD7Z_OP_WRONG_PASSWORD) {
            slot.state = .failed;
            slot.err_code = error.WrongPassword;
            cache.pw_mu.lock();
            cache.pw_failed_once = true;
            cache.pw_mu.unlock();
        } else {
            slot.state = .failed;
            slot.err_code = error.ExtractFailed;
        }
        slot.last_access_ms = sync.monotonicMs();
        slot.cond.broadcast();
        slot.mu.unlock();
        return true;
    }

    fn workerMain(job: *WorkerJob) void {
        const cache = job.cache;
        defer {
            if (job.block_state) |bs| {
                bs.mu.lock();
                bs.running = false;
                bs.cond.broadcast();
                bs.mu.unlock();
            }
            cache.allocator.free(job.indices);
            cache.allocator.destroy(job);
        }

        const pw_prov = sz.PasswordProvider{
            .ctx = cache,
            .func = passwordProviderFn,
        };
        var err_buf: [256]u8 = undefined;
        var arc = sz.Archive.open(
            cache.allocator,
            cache.archive_path,
            cache.forced_format,
            &pw_prov,
            &err_buf,
        ) catch |err| {
            const ex_err: sz.ExtractError = switch (err) {
                error.WrongPassword => error.WrongPassword,
                error.Cancelled => error.Cancelled,
                else => error.ExtractFailed,
            };
            for (job.indices) |idx| {
                const s = &cache.slots[idx];
                s.mu.lock();
                if (s.state == .decoding) {
                    s.state = .failed;
                    s.err_code = ex_err;
                    s.cond.broadcast();
                }
                s.mu.unlock();
            }
            return;
        };
        defer arc.deinit();

        var es = ExtractState{
            .cache = cache,
            .job = job,
        };

        var local_cancel: i32 = 0;
        const cancel_ptr: *volatile i32 = if (job.block_state) |bs| &bs.cancel_flag else &local_cancel;

        var attempt: usize = 0;
        while (attempt < 5) : (attempt += 1) {
            arc.extract(
                job.indices,
                &pw_prov,
                onExtractData,
                onExtractDone,
                &es,
                cancel_ptr,
                &err_buf,
            ) catch |err| {
                if (err == error.WrongPassword and cache.allow_dialog and attempt + 1 < 5 and !cache.shutting_down.load(.acquire)) {
                    cache.pw_mu.lock();
                    cache.pw_failed_once = true;
                    cache.pw_mu.unlock();
                    // Reset failed slots back to decoding for retry
                    for (job.indices) |idx| {
                        const s = &cache.slots[idx];
                        s.mu.lock();
                        if (s.state == .failed and s.err_code != null and s.err_code.? == error.WrongPassword) {
                            s.state = .decoding;
                            s.err_code = null;
                        }
                        s.mu.unlock();
                    }
                    continue;
                }
                // Mark any still-decoding slots as failed
                for (job.indices) |idx| {
                    const s = &cache.slots[idx];
                    s.mu.lock();
                    if (s.state == .decoding) {
                        s.state = .failed;
                        s.err_code = err;
                        s.cond.broadcast();
                    }
                    s.mu.unlock();
                }
                return;
            };
            break;
        }

        // Ensure all requested slots transitioned out of .decoding (e.g. 0-byte items)
        for (job.indices) |idx| {
            const s = &cache.slots[idx];
            s.mu.lock();
            if (s.state == .decoding) {
                if (s.fd < 0) {
                    s.fd = cache.openSlotFile(idx) catch -1;
                }
                s.state = .complete;
                s.cond.broadcast();
            }
            s.mu.unlock();
        }
    }

    fn ensureDecodingStarted(self: *CacheManager, entry_idx: u32) !void {
        const slot = &self.slots[entry_idx];

        if (!slot.is_solid) {
            slot.mu.lock();
            if (slot.state == .complete and slot.fd >= 0) {
                slot.mu.unlock();
                return;
            }
            if (slot.state == .decoding) {
                slot.mu.unlock();
                return;
            }
            // Start dedicated non-solid worker thread for this entry
            slot.state = .decoding;
            slot.bytes_written = 0;
            slot.cached_size = 0;
            slot.err_code = null;
            slot.last_access_ms = sync.monotonicMs();
            if (slot.fd >= 0) {
                _ = c.close(slot.fd);
                slot.fd = -1;
            }
            slot.mu.unlock();

            const idxs = try self.allocator.alloc(u32, 1);
            idxs[0] = entry_idx;
            const job = try self.allocator.create(WorkerJob);
            job.* = .{
                .cache = self,
                .indices = idxs,
                .is_solid_block = false,
                .block_state = null,
                .target_index = entry_idx,
            };
            _ = self.stat_decoder_starts.fetchAdd(1, .monotonic);
            const t = try std.Thread.spawn(.{}, workerMain, .{job});
            self.trackWorker(t);
            return;
        }

        // Solid block: check/start a single extraction pass for the whole block
        const bs = try self.getBlockState(slot.block_index);
        bs.mu.lock();
        defer bs.mu.unlock();

        slot.mu.lock();
        const need_start = (slot.state == .idle or slot.state == .failed or (slot.state == .complete and slot.fd < 0));
        const already_running_here = (slot.state == .decoding);
        slot.mu.unlock();

        if (!need_start or already_running_here) return;

        // If a previous solid-block worker is already running, wait for it to finish
        // so we don't spin on idle slots that weren't in its batch.
        while (bs.running and !self.shutting_down.load(.acquire)) {
            _ = bs.cond.timedWaitMs(&bs.mu, 100);
        }
        if (self.shutting_down.load(.acquire)) return;

        // Re-check slot state after waiting
        slot.mu.lock();
        const still_need = (slot.state == .idle or slot.state == .failed or (slot.state == .complete and slot.fd < 0));
        slot.mu.unlock();
        if (!still_need) return;

        // Collect all entries in this solid block (sorted ascending)
        var block_list: std.ArrayList(u32) = .empty;
        errdefer block_list.deinit(self.allocator);
        for (self.slots, 0..) |*s, i| {
            if (s.is_solid and s.block_index == slot.block_index) {
                try block_list.append(self.allocator, @intCast(i));
            }
        }
        if (block_list.items.len == 0) {
            try block_list.append(self.allocator, entry_idx);
        }

        // Mark uncached entries in this block as decoding
        for (block_list.items) |idx| {
            const s = &self.slots[idx];
            s.mu.lock();
            if (s.state != .complete or s.fd < 0) {
                s.state = .decoding;
                s.bytes_written = 0;
                s.cached_size = 0;
                s.err_code = null;
                s.last_access_ms = sync.monotonicMs();
                if (s.fd >= 0) {
                    _ = c.close(s.fd);
                    s.fd = -1;
                }
            }
            s.mu.unlock();
        }

        bs.running = true;
        @atomicStore(i32, &bs.cancel_flag, 0, .release);
        const owned = try block_list.toOwnedSlice(self.allocator);
        const job = try self.allocator.create(WorkerJob);
        job.* = .{
            .cache = self,
            .indices = owned,
            .is_solid_block = true,
            .block_state = bs,
            .target_index = entry_idx,
        };
        _ = self.stat_decoder_starts.fetchAdd(1, .monotonic);
        const t = try std.Thread.spawn(.{}, workerMain, .{job});
        self.trackWorker(t);
    }

    /// Reads up to `out_buf.len` bytes from `entry_idx` starting at `offset`.
    /// Streams immediately as soon as the decoder reaches `offset` (or even
    /// partial bytes past `offset`), without waiting for the entire entry to finish.
    pub fn readAt(
        self: *CacheManager,
        entry_idx: u32,
        offset: u64,
        out_buf: []u8,
        cancel_flag: ?*std.atomic.Value(bool),
    ) !usize {
        if (entry_idx >= self.slots.len) return error.InvalidEntry;
        if (out_buf.len == 0) return 0;

        const slot = &self.slots[entry_idx];

        // Retry loop handles eviction between wakeup and pread
        var attempts: usize = 0;
        while (attempts < 3) : (attempts += 1) {
            try self.ensureDecodingStarted(entry_idx);

            slot.mu.lock();
            slot.active_readers += 1;
            slot.last_access_ms = sync.monotonicMs();
            defer {
                slot.active_readers -= 1;
                slot.last_access_ms = sync.monotonicMs();
                slot.mu.unlock();
            }

            while (true) {
                if (self.shutting_down.load(.acquire)) return error.Cancelled;
                if (cancel_flag) |cf| {
                    if (cf.load(.acquire)) return error.Cancelled;
                }

                // If evicted while waiting, restart loop
                if (slot.state == .idle) {
                    break;
                }

                // Data available at offset!
                if (slot.fd >= 0 and slot.bytes_written > offset) {
                    const avail = slot.bytes_written - offset;
                    const want: usize = @intCast(@min(avail, @as(u64, out_buf.len)));
                    // Wait until the full FUSE READ request is available (or EOF/error):
                    // in page-cache mode (FOPEN_KEEP_CACHE) the Linux FUSE kernel treats
                    // a short read as EOF and zero-fills the remainder of the folio.
                    if (want >= out_buf.len or slot.state != .decoding) {
                        const fd = slot.fd;
                        slot.mu.unlock();
                        const n = c.pread(fd, out_buf.ptr, want, @intCast(offset));
                        slot.mu.lock();
                        if (n < 0) return error.IoError;
                        return @intCast(n);
                    }
                }

                if (slot.state == .complete) {
                    return 0; // EOF (offset >= size)
                }
                if (slot.state == .failed) {
                    return slot.err_code orelse error.ExtractFailed;
                }

                // Wait briefly so we can also notice INTERRUPT flags promptly
                _ = slot.cond.timedWaitMs(&slot.mu, 100);
            }
        }
        return error.IoError;
    }

    pub fn wakeAll(self: *CacheManager) void {
        for (self.slots) |*s| {
            s.mu.lock();
            s.cond.broadcast();
            s.mu.unlock();
        }
    }
};

fn mkdirRecursive(path: []const u8) !void {
    if (path.len == 0) return;
    var buf: [4096]u8 = undefined;
    if (path.len >= buf.len) return error.PathTooLong;
    @memcpy(buf[0..path.len], path);
    buf[path.len] = 0;

    var i: usize = 1;
    while (i <= path.len) : (i += 1) {
        if (i == path.len or buf[i] == '/') {
            const saved = buf[i];
            buf[i] = 0;
            const rc = c.mkdir(&buf, 0o700);
            if (rc != 0 and std.c._errno().* != c.EEXIST) {
                buf[i] = saved;
                return error.IoError;
            }
            buf[i] = saved;
        }
    }
}
