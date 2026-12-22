const std = @import("std");
const zutil = @import("zutil.zig");
const safety = @import("safety.zig");

pub const c = @import("c");

pub const OpenError = error{
    IoError,
    NotArchive,
    OpenFailed,
    WrongPassword,
    Cancelled,
    MissingVolume,
    InvalidArg,
    Unsupported,
    OutOfMemory,
};

pub const ExtractError = error{
    IoError,
    WrongPassword,
    Cancelled,
    ExtractFailed,
    InvalidArg,
    OutOfMemory,
};

pub const CreateError = error{
    IoError,
    Cancelled,
    Unsupported,
    CreateFailed,
    InvalidArg,
    OutOfMemory,
};

pub const PasswordStatus = enum(i32) {
    unavailable = -1,
    cancelled = 0,
    provided = 1,
};

pub const PasswordProvider = struct {
    ctx: ?*anyopaque = null,
    func: ?*const fn (ctx: ?*anyopaque, out_buf: []u8) PasswordStatus = null,
};

fn cPasswordThunk(ctx: ?*anyopaque, buf: [*c]u8, cap: usize) callconv(.c) c_int {
    if (ctx == null or buf == null or cap == 0) return -1;
    const prov: *const PasswordProvider = @ptrCast(@alignCast(ctx.?));
    const f = prov.func orelse return -1;
    const slice = buf[0 .. cap - 1];
    const status = f(prov.ctx, slice);
    if (status == .provided) {
        buf[cap - 1] = 0;
    }
    return @intFromEnum(status);
}

pub const Entry = struct {
    index: u32,
    path: []u8, // sanitized relative POSIX path
    raw_path: []u8,
    symlink_target: []u8,
    size: u64,
    pack_size: u64,
    mtime_sec: i64,
    mtime_nsec: u32,
    posix_mode: u32,
    win_attrib: u32,
    block_index: u32,
    has_size: bool,
    has_mtime: bool,
    has_posix_mode: bool,
    has_win_attrib: bool,
    has_block: bool,
    is_dir: bool,
    is_encrypted: bool,
    is_symlink: bool,
    is_solid: bool,
    unsafe_path: bool,

    pub fn deinit(self: *Entry, allocator: std.mem.Allocator) void {
        allocator.free(self.path);
        allocator.free(self.raw_path);
        allocator.free(self.symlink_target);
    }
};

pub const CreateItem = struct {
    fs_path: [:0]const u8,
    arc_path: [:0]const u8,
    size: u64,
    mtime_sec: i64,
    mtime_nsec: u32,
    posix_mode: u32,
    is_dir: bool,
    is_symlink: bool,
    symlink_target: ?[:0]const u8 = null,
};

pub fn init() !void {
    if (c.md7z_init() != c.MD7Z_OK) return error.OpenFailed;
}

pub fn formatCount() u32 {
    return c.md7z_format_count();
}

pub fn formatName(index: u32) []const u8 {
    return std.mem.span(c.md7z_format_name(index));
}

pub fn hasRar() bool {
    return c.md7z_has_rar() != 0;
}

pub fn canCreateFormat(format: []const u8) bool {
    var buf: [64]u8 = undefined;
    if (format.len >= buf.len) return false;
    @memcpy(buf[0..format.len], format);
    buf[format.len] = 0;
    return c.md7z_can_create_format(&buf) != 0;
}

pub const Archive = struct {
    allocator: std.mem.Allocator,
    handle: *c.Md7zArchive,
    path: []u8,
    format: []u8,
    entry_list: []Entry,
    is_solid: bool,
    is_multivolume: bool,
    volume_count: u32,
    has_encrypted_headers: bool,
    is_chained_tar: bool,

    pub fn open(
        allocator: std.mem.Allocator,
        path: []const u8,
        forced_format: ?[]const u8,
        pw_provider: ?*const PasswordProvider,
        err_buf: []u8,
    ) OpenError!Archive {
        const path_z = zutil.dupeZ(allocator, path) catch return error.OutOfMemory;
        defer allocator.free(path_z);

        var fmt_z: ?[:0]u8 = null;
        defer if (fmt_z) |fz| allocator.free(fz);
        if (forced_format) |ff| {
            fmt_z = zutil.dupeZ(allocator, ff) catch return error.OutOfMemory;
        }

        var handle_opt: ?*c.Md7zArchive = null;
        const pw_cb: c.md7z_password_cb = if (pw_provider != null and pw_provider.?.func != null) cPasswordThunk else null;
        const pw_ctx: ?*anyopaque = if (pw_provider) |p| @constCast(@ptrCast(p)) else null;

        if (err_buf.len > 0) err_buf[0] = 0;
        const rc = c.md7z_open(
            path_z.ptr,
            if (fmt_z) |fz| fz.ptr else null,
            pw_cb,
            pw_ctx,
            &handle_opt,
            if (err_buf.len > 0) err_buf.ptr else null,
            err_buf.len,
        );
        if (rc != c.MD7Z_OK) {
            return switch (rc) {
                c.MD7Z_ERR_IO => error.IoError,
                c.MD7Z_ERR_NOT_ARCHIVE => error.NotArchive,
                c.MD7Z_ERR_WRONG_PASSWORD => error.WrongPassword,
                c.MD7Z_ERR_CANCELLED => error.Cancelled,
                c.MD7Z_ERR_MISSING_VOLUME => error.MissingVolume,
                c.MD7Z_ERR_INVALID_ARG => error.InvalidArg,
                c.MD7Z_ERR_UNSUPPORTED => error.Unsupported,
                c.MD7Z_ERR_NOMEM => error.OutOfMemory,
                else => error.OpenFailed,
            };
        }
        const handle = handle_opt orelse return error.OpenFailed;
        errdefer c.md7z_close(handle);

        const count = c.md7z_entry_count(handle);
        if (count > safety.Limits.max_entry_count) return error.OpenFailed;

        var list = allocator.alloc(Entry, count) catch return error.OutOfMemory;
        var built: usize = 0;
        errdefer {
            for (list[0..built]) |*e| e.deinit(allocator);
            allocator.free(list);
        }

        var i: u32 = 0;
        while (i < count) : (i += 1) {
            var ce: c.Md7zEntry = undefined;
            if (c.md7z_get_entry(handle, i, &ce) != c.MD7Z_OK) return error.OpenFailed;
            const raw_slice = if (ce.path != null) ce.path[0..ce.path_len] else "";
            const raw_copy = allocator.dupe(u8, raw_slice) catch return error.OutOfMemory;
            errdefer allocator.free(raw_copy);

            var is_unsafe = false;
            const clean_path = safety.sanitizeEntryPath(allocator, raw_slice) catch |err| blk: {
                if (err == error.OutOfMemory) return error.OutOfMemory;
                is_unsafe = true;
                break :blk allocator.dupe(u8, "") catch return error.OutOfMemory;
            };
            errdefer allocator.free(clean_path);

            const sym_slice = if (ce.symlink_target != null) ce.symlink_target[0..ce.symlink_len] else "";
            const sym_copy = allocator.dupe(u8, sym_slice) catch return error.OutOfMemory;

            list[built] = .{
                .index = i,
                .path = clean_path,
                .raw_path = raw_copy,
                .symlink_target = sym_copy,
                .size = ce.size,
                .pack_size = ce.pack_size,
                .mtime_sec = ce.mtime_sec,
                .mtime_nsec = ce.mtime_nsec,
                .posix_mode = ce.posix_mode,
                .win_attrib = ce.win_attrib,
                .block_index = ce.block_index,
                .has_size = ce.has_size != 0,
                .has_mtime = ce.has_mtime != 0,
                .has_posix_mode = ce.has_posix_mode != 0,
                .has_win_attrib = ce.has_win_attrib != 0,
                .has_block = ce.has_block != 0,
                .is_dir = ce.is_dir != 0,
                .is_encrypted = ce.is_encrypted != 0,
                .is_symlink = ce.is_symlink != 0,
                .is_solid = ce.is_solid != 0,
                .unsafe_path = is_unsafe,
            };
            built += 1;
        }

        const path_dup = allocator.dupe(u8, path) catch return error.OutOfMemory;
        errdefer allocator.free(path_dup);
        const fmt_span = std.mem.span(c.md7z_archive_format(handle));
        const fmt_dup = allocator.dupe(u8, fmt_span) catch return error.OutOfMemory;

        return .{
            .allocator = allocator,
            .handle = handle,
            .path = path_dup,
            .format = fmt_dup,
            .entry_list = list,
            .is_solid = c.md7z_archive_is_solid(handle) != 0,
            .is_multivolume = c.md7z_archive_is_multivolume(handle) != 0,
            .volume_count = c.md7z_archive_volume_count(handle),
            .has_encrypted_headers = c.md7z_archive_has_encrypted_headers(handle) != 0,
            .is_chained_tar = c.md7z_archive_is_chained_tar(handle) != 0,
        };
    }

    pub fn deinit(self: *Archive) void {
        for (self.entry_list) |*e| e.deinit(self.allocator);
        self.allocator.free(self.entry_list);
        self.allocator.free(self.path);
        self.allocator.free(self.format);
        c.md7z_close(self.handle);
    }

    pub fn entries(self: *const Archive) []const Entry {
        return self.entry_list;
    }

    pub const DataFn = *const fn (ctx: ?*anyopaque, index: u32, data: []const u8) bool;
    pub const DoneFn = *const fn (ctx: ?*anyopaque, index: u32, op_res: i32) bool;

    const ExtractBridge = struct {
        user_ctx: ?*anyopaque,
        on_data: DataFn,
        on_done: ?DoneFn,
    };

    fn cDataThunk(ctx: ?*anyopaque, idx: u32, ptr: [*c]const u8, len: usize) callconv(.c) c_int {
        const b: *const ExtractBridge = @ptrCast(@alignCast(ctx.?));
        const slice: []const u8 = if (len > 0 and ptr != null) ptr[0..len] else &.{};
        return if (b.on_data(b.user_ctx, idx, slice)) 0 else 1;
    }

    fn cDoneThunk(ctx: ?*anyopaque, idx: u32, op_res: i32) callconv(.c) c_int {
        const b: *const ExtractBridge = @ptrCast(@alignCast(ctx.?));
        if (b.on_done) |f| {
            return if (f(b.user_ctx, idx, op_res)) 0 else 1;
        }
        return 0;
    }

    pub fn extract(
        self: *Archive,
        indices: ?[]const u32,
        pw_provider: ?*const PasswordProvider,
        on_data: DataFn,
        on_done: ?DoneFn,
        user_ctx: ?*anyopaque,
        cancel_flag: ?*volatile i32,
        err_buf: []u8,
    ) ExtractError!void {
        var bridge = ExtractBridge{
            .user_ctx = user_ctx,
            .on_data = on_data,
            .on_done = on_done,
        };
        const pw_cb: c.md7z_password_cb = if (pw_provider != null and pw_provider.?.func != null) cPasswordThunk else null;
        const pw_ctx: ?*anyopaque = if (pw_provider) |p| @constCast(@ptrCast(p)) else null;
        const idxs_ptr: [*c]const u32 = if (indices) |sl| (if (sl.len > 0) sl.ptr else null) else null;
        const idxs_len: u32 = if (indices) |sl| @intCast(sl.len) else 0;

        if (err_buf.len > 0) err_buf[0] = 0;
        const rc = c.md7z_extract(
            self.handle,
            idxs_ptr,
            idxs_len,
            pw_cb,
            pw_ctx,
            cDataThunk,
            cDoneThunk,
            &bridge,
            cancel_flag,
            if (err_buf.len > 0) err_buf.ptr else null,
            err_buf.len,
        );
        if (rc != c.MD7Z_OK) {
            return switch (rc) {
                c.MD7Z_ERR_IO => error.IoError,
                c.MD7Z_ERR_WRONG_PASSWORD => error.WrongPassword,
                c.MD7Z_ERR_CANCELLED => error.Cancelled,
                c.MD7Z_ERR_INVALID_ARG => error.InvalidArg,
                else => error.ExtractFailed,
            };
        }
    }
};

pub const ProgressFn = *const fn (ctx: ?*anyopaque, completed: u64, total: u64) bool;

const ProgressBridge = struct {
    user_ctx: ?*anyopaque,
    on_progress: ProgressFn,
};

fn cProgressThunk(ctx: ?*anyopaque, completed: u64, total: u64) callconv(.c) c_int {
    const b: *const ProgressBridge = @ptrCast(@alignCast(ctx.?));
    return if (b.on_progress(b.user_ctx, completed, total)) 0 else 1;
}

pub fn create(
    allocator: std.mem.Allocator,
    out_path: []const u8,
    format: []const u8,
    items: []const CreateItem,
    password: ?[:0]const u8,
    encrypt_headers: bool,
    level: i32,
    on_progress: ?ProgressFn,
    user_ctx: ?*anyopaque,
    cancel_flag: ?*volatile i32,
    err_buf: []u8,
) CreateError!void {
    const out_z = zutil.dupeZ(allocator, out_path) catch return error.OutOfMemory;
    defer allocator.free(out_z);
    const fmt_z = zutil.dupeZ(allocator, format) catch return error.OutOfMemory;
    defer allocator.free(fmt_z);

    const c_items = allocator.alloc(c.Md7zCreateItem, items.len) catch return error.OutOfMemory;
    defer allocator.free(c_items);
    for (items, 0..) |it, i| {
        c_items[i] = .{
            .fs_path = it.fs_path.ptr,
            .arc_path = it.arc_path.ptr,
            .size = it.size,
            .mtime_sec = it.mtime_sec,
            .mtime_nsec = it.mtime_nsec,
            .posix_mode = it.posix_mode,
            .is_dir = if (it.is_dir) 1 else 0,
            .is_symlink = if (it.is_symlink) 1 else 0,
            .symlink_target = if (it.symlink_target) |st| st.ptr else null,
        };
    }

    var pbridge = ProgressBridge{
        .user_ctx = user_ctx,
        .on_progress = on_progress orelse undefined,
    };

    if (err_buf.len > 0) err_buf[0] = 0;
    const rc = c.md7z_create(
        out_z.ptr,
        fmt_z.ptr,
        if (c_items.len > 0) c_items.ptr else null,
        @intCast(c_items.len),
        if (password) |pw| pw.ptr else null,
        if (encrypt_headers) 1 else 0,
        level,
        if (on_progress != null) cProgressThunk else null,
        if (on_progress != null) &pbridge else null,
        cancel_flag,
        if (err_buf.len > 0) err_buf.ptr else null,
        err_buf.len,
    );
    if (rc != c.MD7Z_OK) {
        return switch (rc) {
            c.MD7Z_ERR_IO => error.IoError,
            c.MD7Z_ERR_CANCELLED => error.Cancelled,
            c.MD7Z_ERR_UNSUPPORTED => error.Unsupported,
            c.MD7Z_ERR_INVALID_ARG => error.InvalidArg,
            c.MD7Z_ERR_NOMEM => error.OutOfMemory,
            else => error.CreateFailed,
        };
    }
}
