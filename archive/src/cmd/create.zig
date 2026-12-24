const std = @import("std");
const cli = @import("../cli.zig");
const dialog = @import("../dialog.zig");
const sz = @import("../sevenzip.zig");
const volume = @import("../volume.zig");
const zutil = @import("../zutil.zig");

const Alloc = std.mem.Allocator;

const Option = enum {
    @"--dialog",
    @"--no-dialog",
    @"--folder",
    @"--name",
    @"--format",
    @"--password-stdin",
    @"--password-fd",
    @"--encrypt-headers",
    @"--level",
    @"-",
};

/// What to create; the dialogs fill in what the command line left out.
const Spec = struct {
    name: ?[]const u8 = null,
    format: ?[]const u8 = null,
    password: ?[]u8 = null,
    encrypt_headers: bool = false,
};

pub fn run(allocator: Alloc, args: []const []const u8) !u8 {
    var arena_state: std.heap.ArenaAllocator = .init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var spec: Spec = .{};
    defer if (spec.password) |p| zutil.freeSecret(allocator, p);
    var folder: []const u8 = ".";
    var password_stdin = false;
    var password_fd: ?i32 = null;
    var interactive = false;
    var no_dialog = false;
    var level: i32 = -1;
    var files: std.ArrayList([]const u8) = .empty;

    var it: cli.Args = .{ .rest = args };
    while (it.next()) |arg| switch (arg) {
        .path => |p| try files.append(arena, p),
        .option => |o| switch (std.meta.stringToEnum(Option, o) orelse {
            cli.stderrPrint("md-archive create: unknown option: {s}\n", .{o});
            return 2;
        }) {
            .@"--dialog" => interactive = true,
            .@"--no-dialog" => no_dialog = true,
            .@"--folder" => folder = it.value() orelse return 2,
            .@"--name" => spec.name = it.value() orelse return 2,
            .@"--format" => spec.format = normalizeFormat(it.value() orelse return 2),
            .@"--password-stdin" => password_stdin = true,
            .@"--password-fd" => password_fd = std.fmt.parseInt(i32, it.value() orelse return 2, 10) catch return 2,
            .@"--encrypt-headers" => spec.encrypt_headers = true,
            .@"--level" => level = std.fmt.parseInt(i32, it.value() orelse return 2, 10) catch -1,
            .@"-" => try files.append(arena, o),
        },
    };
    if (files.items.len == 0) {
        cli.stderrPrint("md-archive create: at least one file or directory is required\n", .{});
        return 2;
    }

    if (password_stdin) password_fd = std.posix.STDIN_FILENO;
    if (password_fd) |fd| spec.password = readPasswordFromFd(allocator, fd);

    const stem = volume.archiveStem(files.items[0]);
    const default_name = if (stem.len > 0) stem else "archive";
    if (interactive and !no_dialog and (spec.name == null or spec.format == null)) {
        if (!try askSpec(allocator, arena, &spec, default_name)) return 1;
    }
    const format = spec.format orelse "zip";
    const file_name = try withExtension(arena, spec.name orelse default_name, format);

    const out_path = blk: {
        var dir = std.Io.Dir.cwd().createDirPathOpen(zutil.io, folder, .{}) catch {
            cli.stderrPrint("md-archive create: cannot open folder '{s}'\n", .{folder});
            return 1;
        };
        defer dir.close(zutil.io);
        const free_name = zutil.nonClashName(arena, dir, file_name) catch {
            cli.stderrPrint("md-archive create: cannot choose output name\n", .{});
            return 1;
        };
        break :blk try std.fmt.allocPrintSentinel(arena, "{s}/{s}", .{ folder, free_name }, 0);
    };

    var items: std.ArrayList(sz.CreateItem) = .empty;
    for (files.items) |path| {
        const base = zutil.basename(path);
        if (base.len == 0) continue;
        collectPath(arena, &items, path, base) catch |e| {
            cli.report(allocator, no_dialog, "Cannot add {s}: {s}", .{ path, @errorName(e) });
            return 1;
        };
    }
    if (items.items.len == 0) {
        cli.stderrPrint("md-archive create: no files to add\n", .{});
        return 1;
    }

    const password_z: ?[:0]u8 = if (spec.password) |p| try allocator.dupeSentinel(u8, p, 0) else null;
    defer if (password_z) |p| zutil.freeSecret(allocator, p[0 .. p.len + 1]);

    var cancel_flag: i32 = 0;
    var progress: Progress = .{ .cancel_flag = &cancel_flag };
    if (!no_dialog) progress.dialog = dialog.Progress.start(allocator, "Creating Archive", file_name);
    defer if (progress.dialog) |p| p.finish();

    var err_buf: [512]u8 = undefined;
    sz.create(
        allocator,
        out_path,
        format,
        items.items,
        password_z,
        spec.encrypt_headers and std.mem.eql(u8, format, "7z"),
        level,
        Progress.update,
        &progress,
        &cancel_flag,
        &err_buf,
    ) catch |e| {
        switch (e) {
            error.Unsupported => {
                const detail = std.mem.sliceTo(&err_buf, 0);
                const msg = if (detail.len > 0) detail else "Format is not supported for creation";
                if (no_dialog) cli.stderrPrint("md-archive create: {s}\n", .{msg}) else dialog.showError(allocator, "md-archive", msg);
            },
            error.Cancelled => std.Io.Dir.cwd().deleteFile(zutil.io, out_path) catch {}, // partial output
            else => cli.report(allocator, no_dialog, "Failed to create archive: {s}", .{@errorName(e)}),
        }
        return 1;
    };
    if (progress.dialog) |p| p.setPercent(100);
    cli.stdoutPrint("{s}\n", .{out_path});
    return 0;
}

/// Asks for the name, format and password that are still missing. False if cancelled.
fn askSpec(allocator: Alloc, arena: Alloc, spec: *Spec, default_name: []const u8) !bool {
    const answer = dialog.showForms(
        arena,
        "Create Archive",
        "Archive name and format",
        "Name",
        "Format",
        "zip|7z|tar.gz|tar.xz|tar.bz2",
    ) orelse return false;
    if (spec.name == null and answer.entry.len > 0) spec.name = answer.entry;
    if (spec.name == null) spec.name = default_name;
    if (spec.format == null) {
        const format = normalizeFormat(std.mem.trim(u8, answer.combo, " \t\r\n"));
        spec.format = if (format.len > 0) format else "zip";
    }

    const is_7z = std.mem.eql(u8, spec.format.?, "7z");
    if (spec.password != null or !(is_7z or std.mem.eql(u8, spec.format.?, "zip"))) return true;
    if (!dialog.confirmQuestion(allocator, "Create Archive", "Protect the archive with a password?")) return true;
    spec.password = cli.promptPassword(allocator, "Archive password") catch return true;
    if (is_7z and dialog.confirmQuestion(allocator, "Create Archive", "Also encrypt the file names (7z header encryption)?")) {
        spec.encrypt_headers = true;
    }
    return true;
}

/// The first line of `fd`, or null if it is empty.
fn readPasswordFromFd(allocator: Alloc, fd: i32) ?[]u8 {
    var buf: [1024]u8 = undefined;
    defer std.crypto.secureZero(u8, &buf);
    const file: std.Io.File = .{ .handle = fd, .flags = .{ .nonblocking = false } };
    var reader = file.readerStreaming(zutil.io, &buf);
    const first = (reader.interface.takeDelimiter('\n') catch return null) orelse return null;
    const line = std.mem.trimEnd(u8, first, "\r");
    if (line.len == 0) return null;
    return allocator.dupe(u8, line) catch null;
}

const format_aliases: std.StaticStringMap([]const u8) = .initComptime(.{
    .{ "tgz", "tar.gz" },
    .{ "txz", "tar.xz" },
    .{ "tbz2", "tar.bz2" },
    .{ "tbz", "tar.bz2" },
    .{ "tzst", "tar.zst" },
    .{ "zst", "tar.zst" },
});

fn normalizeFormat(format: []const u8) []const u8 {
    return format_aliases.get(format) orelse format;
}

/// `name` ending in the extension of a known, normalized `format`.
fn withExtension(arena: Alloc, name: []const u8, format: []const u8) ![]const u8 {
    const known = [_][]const u8{ "zip", "7z", "tar", "tar.gz", "tar.xz", "tar.bz2", "tar.zst", "gz", "bz2", "xz" };
    for (known) |k| {
        if (!std.mem.eql(u8, k, format)) continue;
        const ext = try std.mem.concat(arena, u8, &.{ ".", k });
        if (std.ascii.endsWithIgnoreCase(name, ext)) break;
        return std.mem.concat(arena, u8, &.{ name, ext });
    }
    return name;
}

/// Adds `fs_path`, and everything below it, as `arc_path`. Skips special files.
fn collectPath(arena: Alloc, items: *std.ArrayList(sz.CreateItem), fs_path: []const u8, arc_path: []const u8) !void {
    const cwd = std.Io.Dir.cwd();
    const st = try cwd.statFile(zutil.io, fs_path, .{ .follow_symlinks = false });
    const file_type: u32 = switch (st.kind) {
        .directory => std.posix.S.IFDIR,
        .sym_link => std.posix.S.IFLNK,
        .file => std.posix.S.IFREG,
        else => return,
    };
    var target: [std.fs.max_path_bytes]u8 = undefined;
    try items.append(arena, .{
        .symlink_target = if (st.kind == .sym_link)
            try arena.dupeSentinel(u8, target[0..try cwd.readLink(zutil.io, fs_path, &target)], 0)
        else
            null,
        .fs_path = try arena.dupeSentinel(u8, fs_path, 0),
        .arc_path = try arena.dupeSentinel(u8, arc_path, 0),
        .size = if (st.kind == .file) st.size else 0,
        .mtime_sec = @intCast(@divFloor(st.mtime.nanoseconds, std.time.ns_per_s)),
        .mtime_nsec = @intCast(@mod(st.mtime.nanoseconds, std.time.ns_per_s)),
        .posix_mode = file_type | (st.permissions.toMode() & 0o7777),
        .is_dir = st.kind == .directory,
        .is_symlink = st.kind == .sym_link,
    });
    if (st.kind != .directory) return;

    var dir = try cwd.openDir(zutil.io, fs_path, .{ .iterate = true });
    defer dir.close(zutil.io);
    var it = dir.iterate();
    while (try it.next(zutil.io)) |entry| {
        const child_fs = try std.fmt.allocPrint(arena, "{s}/{s}", .{ fs_path, entry.name });
        const child_arc = try std.fmt.allocPrint(arena, "{s}/{s}", .{ arc_path, entry.name });
        collectPath(arena, items, child_fs, child_arc) catch continue;
    }
}

const Progress = struct {
    dialog: ?*dialog.Progress = null,
    cancel_flag: *volatile i32,

    fn update(ctx: ?*anyopaque, completed: u64, total: u64) bool {
        const self: *Progress = @ptrCast(@alignCast(ctx.?));
        const p = self.dialog orelse return true;
        p.setFraction(completed, total);
        if (!p.pollCancelled()) return true;
        self.cancel_flag.* = 1;
        return false;
    }
};
