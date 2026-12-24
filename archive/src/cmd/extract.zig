const std = @import("std");
const cli = @import("../cli.zig");
const dialog = @import("../dialog.zig");
const safety = @import("../safety.zig");
const sz = @import("../sevenzip.zig");
const volume = @import("../volume.zig");
const zutil = @import("../zutil.zig");

const c = @import("c");

const Alloc = std.mem.Allocator;

const Option = enum { @"--here", @"--to", @"--folder", @"--no-dialog", @"--file-selection", @"-" };
const Mode = enum { here, to };

pub fn run(allocator: Alloc, args: []const []const u8) !u8 {
    var mode: Mode = .here;
    var to_dir: ?[]const u8 = null; // null asks in a dialog
    var folder: []const u8 = ".";
    var no_dialog = false;
    var paths: std.ArrayList([]const u8) = .empty;
    defer paths.deinit(allocator);

    var it: cli.Args = .{ .rest = args };
    while (it.next()) |arg| switch (arg) {
        .path => |p| try paths.append(allocator, p),
        .option => |o| switch (std.meta.stringToEnum(Option, o) orelse {
            cli.stderrPrint("md-archive extract: unknown option: {s}\n", .{o});
            return 2;
        }) {
            .@"--here" => mode = .here,
            .@"--to" => {
                mode = .to;
                const has_dir = it.rest.len > 0 and !std.mem.startsWith(u8, it.rest[0], "-");
                to_dir = if (has_dir) it.value() else null;
            },
            .@"--file-selection" => {
                mode = .to;
                to_dir = null;
            },
            .@"--folder" => folder = it.value() orelse return 2,
            .@"--no-dialog" => no_dialog = true,
            .@"-" => try paths.append(allocator, o),
        },
    };
    if (paths.items.len == 0) {
        cli.stderrPrint("md-archive extract: archive path required\n", .{});
        return 2;
    }

    const archives = try volume.deduplicateSelection(allocator, paths.items);
    defer {
        for (archives) |p| allocator.free(p);
        allocator.free(archives);
    }

    var picked: ?[]u8 = null;
    defer if (picked) |d| allocator.free(d);
    const dest_dir = switch (mode) {
        .here => folder,
        .to => to_dir orelse if (no_dialog) "." else dir: {
            picked = dialog.selectFolder(allocator, "Extract to folder");
            break :dir picked orelse return 1; // cancelled
        },
    };

    var rc: u8 = 0;
    for (archives) |path| {
        extractOne(allocator, path, dest_dir, mode, no_dialog) catch {
            rc = 1;
        };
    }
    return rc;
}

/// Extracts one archive and reports its own errors.
fn extractOne(allocator: Alloc, path: []const u8, dest_dir: []const u8, mode: Mode, no_dialog: bool) !void {
    try cli.ensureNotMissingVolume(allocator, path, no_dialog);
    const archive_real = cli.archiveRealPath(allocator, path) catch |e| {
        cli.report(allocator, no_dialog, "Cannot extract {s}: {s}", .{ path, @errorName(e) });
        return e;
    };
    defer allocator.free(archive_real);

    var err_buf: [512]u8 = undefined;
    var pw: cli.Password = .{ .allocator = allocator, .archive_path = archive_real };
    defer pw.deinit();
    var arc = pw.openArchive(&err_buf) catch |e| {
        const reason = cli.friendlyError(e, std.mem.sliceTo(&err_buf, 0));
        cli.report(allocator, no_dialog, "Cannot extract {s}: {s}", .{ zutil.basename(path), reason });
        return e;
    };
    defer arc.deinit();

    extractArchive(allocator, &arc, dest_dir, mode, &pw, no_dialog) catch |e| {
        cli.report(allocator, no_dialog, "Extraction failed: {s}", .{@errorName(e)});
        return e;
    };
}

fn extractArchive(allocator: Alloc, arc: *sz.Archive, dest_dir: []const u8, mode: Mode, pw: *cli.Password, no_dialog: bool) !void {
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    const plan = try prepare(arena.allocator(), arc.entries, pw.archive_path, dest_dir, mode);
    defer plan.root.close(zutil.io);

    var total_bytes: u64 = 0;
    for (plan.indices) |idx| {
        const e = &arc.entries[idx];
        if (!e.is_dir) total_bytes += e.size;
    }

    var cancel_flag: i32 = 0;
    var sink: Sink = .{
        .allocator = allocator,
        .root = plan.root,
        .entries = arc.entries,
        .dest_paths = plan.dest_paths,
        .total_bytes = total_bytes,
        .cancel_flag = &cancel_flag,
    };
    defer sink.closeCurrent();
    defer sink.link.deinit(allocator);

    if (!no_dialog) sink.progress = dialog.Progress.start(allocator, "Extracting", zutil.basename(pw.archive_path));
    defer if (sink.progress) |p| p.finish();

    const prov = pw.provider();
    var err_buf: [512]u8 = undefined;
    var attempt: usize = 1;
    while (true) : (attempt += 1) {
        arc.extract(plan.indices, &prov, Sink.onData, Sink.onDone, &sink, &cancel_flag, &err_buf) catch |e| {
            const wrong_pw = e == error.WrongPassword or sink.wrong_password;
            if (wrong_pw and !no_dialog and attempt < 5) {
                pw.failed_once = true;
                sink.failed = false;
                sink.wrong_password = false;
                sink.closeCurrent();
                continue;
            }
            return if (sink.failed) error.ExtractFailed else e;
        };
        break;
    }
    if (sink.failed) return error.ExtractFailed;
    if (cancel_flag != 0) return error.Cancelled;

    if (sink.progress) |p| p.setPercent(100);
}

const Plan = struct {
    root: std.Io.Dir,
    dest_paths: []const ?[]const u8, // per entry, null if skipped
    indices: []const u32,
};

/// Decides where every entry goes without overwriting anything, and creates the
/// directories and safe symlinks; files are created as their data arrives.
fn prepare(arena: Alloc, entries: []const sz.Entry, archive_path: []const u8, dest_dir: []const u8, mode: Mode) !Plan {
    var dest = try std.Io.Dir.cwd().createDirPathOpen(zutil.io, dest_dir, .{});
    defer dest.close(zutil.io);

    // Top-level names and what they are renamed to.
    var tops: std.array_hash_map.String([]const u8) = .empty;
    for (entries) |e| {
        if (e.unsafe_path or e.path.len == 0) continue;
        const top = std.mem.sliceTo(e.path, '/');
        try tops.put(arena, top, top);
    }
    if (tops.count() == 0) return error.NoSafeEntries;

    // --here with several top-level names extracts into a new folder.
    var root_path = dest_dir;
    if (mode == .here and tops.count() > 1) {
        const stem = volume.archiveStem(archive_path);
        root_path = try createDirClashFree(arena, dest, dest_dir, if (stem.len > 0) stem else "archive");
    } else {
        for (tops.keys(), tops.values()) |top, *renamed| renamed.* = try zutil.nonClashName(arena, dest, top);
    }
    var root = try std.Io.Dir.cwd().openDir(zutil.io, root_path, .{});
    errdefer root.close(zutil.io);

    const dest_paths = try arena.alloc(?[]const u8, entries.len);
    var indices: std.ArrayList(u32) = .empty;
    for (entries, dest_paths, 0..) |e, *dest_path, idx| {
        dest_path.* = null;
        if (e.unsafe_path or e.path.len == 0) continue;
        if (e.size > safety.Limits.max_single_entry_size) continue;
        const top = std.mem.sliceTo(e.path, '/');
        dest_path.* = try std.mem.concat(arena, u8, &.{ tops.get(top).?, e.path[top.len..] });
        try indices.append(arena, @intCast(idx));
    }
    if (indices.items.len == 0) return error.NoSafeEntries;

    for (entries, dest_paths) |e, dest_path| {
        const rel = dest_path orelse continue;
        if (e.is_dir) {
            safety.ensureDirBeneath(root, rel) catch {};
        } else if (e.is_symlink and safeSymlinkTarget(rel, e.symlink_target)) {
            safety.ensureDirBeneath(root, std.fs.path.dirname(rel) orelse "") catch continue;
            root.symLink(zutil.io, e.symlink_target, rel, .{}) catch {};
        }
    }

    return .{ .root = root, .dest_paths = dest_paths, .indices = indices.items };
}

/// Creates a new directory named after `base_name` in the parent and returns its path.
fn createDirClashFree(arena: Alloc, parent: std.Io.Dir, parent_path: []const u8, base_name: []const u8) ![]u8 {
    for (0..zutil.max_clashes) |i| {
        const cand = try zutil.clashCandidate(arena, base_name, i);
        parent.createDir(zutil.io, cand, .fromMode(0o755)) catch |err| switch (err) {
            error.PathAlreadyExists => continue,
            else => return err,
        };
        return std.fmt.allocPrint(arena, "{s}/{s}", .{ parent_path, cand });
    }
    return error.NameConflict;
}

/// Whether a symlink at `link_rel` stays inside the extraction root.
fn safeSymlinkTarget(link_rel: []const u8, target: []const u8) bool {
    if (target.len == 0 or target[0] == '/') return false;
    if (std.mem.indexOfScalar(u8, target, 0) != null) return false;
    // Depth of the link's directory; entry paths are clean, so each '/' is one level.
    var depth = std.mem.count(u8, link_rel, "/");
    var it = std.mem.tokenizeScalar(u8, target, '/');
    while (it.next()) |seg| {
        if (std.mem.eql(u8, seg, ".")) continue;
        if (std.mem.eql(u8, seg, "..")) {
            if (depth == 0) return false;
            depth -= 1;
        } else {
            depth += 1;
        }
    }
    return true;
}

/// Writes decoded data to files beneath `root`.
const Sink = struct {
    allocator: Alloc,
    root: std.Io.Dir,
    entries: []const sz.Entry,
    dest_paths: []const ?[]const u8,
    current_idx: ?u32 = null,
    current: ?std.Io.File = null,
    /// The target of the symlink being decoded, for formats that keep it as the entry's data.
    link: std.ArrayList(u8) = .empty,
    failed: bool = false,
    wrong_password: bool = false,
    bytes_written: u64 = 0,
    total_bytes: u64,
    progress: ?*dialog.Progress = null,
    cancel_flag: *volatile i32,

    fn closeCurrent(self: *Sink) void {
        if (self.current) |file| file.close(zutil.io);
        self.current = null;
        self.current_idx = null;
    }

    fn fail(self: *Sink) bool {
        self.failed = true;
        return false;
    }

    fn isLinkData(self: *const Sink, index: u32) bool {
        if (index >= self.entries.len or self.dest_paths[index] == null) return false;
        const entry = &self.entries[index];
        return entry.is_symlink and !entry.is_dir and entry.symlink_target.len == 0;
    }

    fn createLink(self: *Sink, rel: []const u8) void {
        defer self.link.clearRetainingCapacity();
        if (!safeSymlinkTarget(rel, self.link.items)) return;
        safety.ensureDirBeneath(self.root, std.fs.path.dirname(rel) orelse "") catch return;
        self.root.symLink(zutil.io, self.link.items, rel, .{}) catch {};
    }

    /// Where the entry's data goes, or null if it is not a file to extract.
    fn filePath(self: *const Sink, index: u32) ?[]const u8 {
        if (index >= self.entries.len) return null;
        const entry = &self.entries[index];
        return if (entry.is_dir or entry.is_symlink) null else self.dest_paths[index];
    }

    fn onData(ctx: ?*anyopaque, index: u32, data: []const u8) bool {
        const self: *Sink = @ptrCast(@alignCast(ctx.?));
        if (self.failed) return false;
        if (self.isLinkData(index)) {
            if (self.link.items.len + data.len > std.fs.max_path_bytes) return self.fail();
            self.link.appendSlice(self.allocator, data) catch return self.fail();
            return true;
        }
        const rel = self.filePath(index) orelse return true;

        if (self.current_idx != index) {
            self.closeCurrent();
            self.current = safety.createFileBeneath(self.allocator, self.root, rel) catch return self.fail();
            self.current_idx = index;
        }

        self.current.?.writeStreamingAll(zutil.io, data) catch return self.fail();
        self.bytes_written += data.len;
        if (self.progress) |p| {
            p.setFraction(self.bytes_written, self.total_bytes);
            if (p.pollCancelled()) self.cancel_flag.* = 1;
        }
        return true;
    }

    fn onDone(ctx: ?*anyopaque, index: u32, op_res: i32) bool {
        const self: *Sink = @ptrCast(@alignCast(ctx.?));
        const had_stream = self.current_idx == index;
        if (had_stream) self.closeCurrent();
        if (op_res != c.MD7Z_OP_OK) {
            if (op_res == c.MD7Z_OP_WRONG_PASSWORD) self.wrong_password = true;
            return self.fail();
        }
        if (self.failed) return false;
        if (had_stream) return true;
        if (self.isLinkData(index)) {
            self.createLink(self.dest_paths[index].?);
            return true;
        }
        // Zero-length files get no data, so create them here.
        const rel = self.filePath(index) orelse return true;
        const file = safety.createFileBeneath(self.allocator, self.root, rel) catch return self.fail();
        file.close(zutil.io);
        return true;
    }
};
