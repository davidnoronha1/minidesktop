const std = @import("std");
const zutil = @import("zutil.zig");

const c = @import("c");

/// Checks if `s` consists entirely of ASCII digits.
fn allDigits(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |ch| {
        if (!std.ascii.isDigit(ch)) return false;
    }
    return true;
}

fn dirName(path: []const u8) []const u8 {
    if (std.mem.lastIndexOfScalar(u8, path, '/')) |idx| {
        if (idx == 0) return "/";
        return path[0..idx];
    }
    return ".";
}

fn joinDirBase(allocator: std.mem.Allocator, dir: []const u8, base: []const u8) ![]u8 {
    if (std.mem.eql(u8, dir, "/")) {
        return std.fmt.allocPrint(allocator, "/{s}", .{base});
    }
    if (std.mem.eql(u8, dir, ".")) {
        return allocator.dupe(u8, base);
    }
    return std.fmt.allocPrint(allocator, "{s}/{s}", .{ dir, base });
}

/// Joins `dir` and `base`; returns the path if a file exists there.
fn existingPath(allocator: std.mem.Allocator, dir: []const u8, base: []const u8) !?[]u8 {
    const path = try joinDirBase(allocator, dir, base);
    errdefer allocator.free(path);
    const path_z = try allocator.dupeSentinel(u8, path, 0);
    defer allocator.free(path_z);
    if (c.access(path_z.ptr, c.F_OK) == 0) return path;
    allocator.free(path);
    return null;
}

/// The first volume's name, if `base` is a later volume of the form
/// `name.002` or `name.part2.rar` (any zero padding, which is preserved).
fn firstVolumeName(allocator: std.mem.Allocator, base: []const u8) !?[]u8 {
    const one: u32 = 1;
    if (std.mem.lastIndexOfScalar(u8, base, '.')) |dot| {
        const ext = base[dot + 1 ..];
        if (ext.len >= 3 and allDigits(ext) and (std.fmt.parseInt(u64, ext, 10) catch 0) > 1) {
            return try std.fmt.allocPrint(allocator, "{s}.{d:0>[2]}", .{ base[0..dot], one, ext.len });
        }
    }
    if (std.ascii.endsWithIgnoreCase(base, ".rar")) {
        const stem = base[0 .. base.len - 4];
        if (std.mem.lastIndexOf(u8, stem, ".part")) |pidx| {
            const digits = stem[pidx + 5 ..];
            if (allDigits(digits) and (std.fmt.parseInt(u64, digits, 10) catch 0) > 1) {
                return try std.fmt.allocPrint(allocator, "{s}.part{d:0>[3]}{s}", .{ stem[0..pidx], one, base[stem.len..], digits.len });
            }
        }
    }
    return null;
}

/// Resolves any non-first multivolume path to its first volume path:
///   foo.7z.002       -> foo.7z.001
///   foo.part02.rar   -> foo.part01.rar
///   foo.part2.rar    -> foo.part1.rar
///   foo.z01          -> foo.zip  (if foo.zip exists)
///   foo.r00          -> foo.rar  (if foo.rar exists)
/// Returns an owned slice (always allocated with `allocator`).
pub fn resolveFirstVolume(allocator: std.mem.Allocator, path: []const u8) ![]u8 {
    const dir = dirName(path);
    const base = zutil.basename(path);

    // Numeric split volumes and RAR partN.rar
    if (try firstVolumeName(allocator, base)) |first_base| {
        defer allocator.free(first_base);
        if (try existingPath(allocator, dir, first_base)) |found| return found;
    }

    // Split zip (*.z01 -> *.zip) and old RAR (*.r00 -> *.rar)
    if (std.mem.lastIndexOfScalar(u8, base, '.')) |dot| {
        const ext = base[dot + 1 ..];
        if (ext.len >= 3 and allDigits(ext[1..])) {
            const main_ext: ?[]const u8 = switch (ext[0]) {
                'z', 'Z' => "zip",
                'r', 'R' => "rar",
                else => null,
            };
            if (main_ext) |me| {
                const first_base = try std.fmt.allocPrint(allocator, "{s}.{s}", .{ base[0..dot], me });
                defer allocator.free(first_base);
                if (try existingPath(allocator, dir, first_base)) |found| return found;
            }
        }
    }

    return allocator.dupe(u8, path);
}

/// Checks if a `.001` archive is missing its first volume when given `.002`, etc.
/// Returns the expected missing volume name (allocated) or null if ok / not applicable.
pub fn missingFirstVolumeName(allocator: std.mem.Allocator, path: []const u8) !?[]u8 {
    const first_base = try firstVolumeName(allocator, zutil.basename(path)) orelse return null;
    errdefer allocator.free(first_base);
    if (try existingPath(allocator, dirName(path), first_base)) |found| {
        allocator.free(found);
        allocator.free(first_base);
        return null;
    }
    return first_base;
}

/// Checks a `.001` sequence for gaps (e.g. `.001` and `.003` exist, `.002` missing).
/// Returns the missing volume basename if a gap is found, else null.
pub fn checkSplitGap(allocator: std.mem.Allocator, first_path: []const u8) !?[]u8 {
    const dir = dirName(first_path);
    const base = zutil.basename(first_path);

    const dot = std.mem.lastIndexOfScalar(u8, base, '.') orelse return null;
    const ext = base[dot + 1 ..];
    if (ext.len < 3 or !allDigits(ext) or (std.fmt.parseInt(u64, ext, 10) catch 0) != 1) return null;

    // Bounded scan: stop after 8 consecutive missing volumes, or at 999.
    var first_gap: ?u64 = null;
    var consecutive_missing: usize = 0;
    var i: u64 = 2;
    while (i <= 999 and consecutive_missing < 8) : (i += 1) {
        const vol_base = try std.fmt.allocPrint(allocator, "{s}.{d:0>3}", .{ base[0..dot], i });
        defer allocator.free(vol_base);
        if (try existingPath(allocator, dir, vol_base)) |found| {
            allocator.free(found);
            if (first_gap) |g| return try std.fmt.allocPrint(allocator, "{s}.{d:0>3}", .{ base[0..dot], g });
            consecutive_missing = 0;
        } else {
            if (first_gap == null) first_gap = i;
            consecutive_missing += 1;
        }
    }
    return null;
}

/// Resolves each path to its first volume and removes duplicates while preserving order.
pub fn deduplicateSelection(allocator: std.mem.Allocator, paths: []const []const u8) ![][]u8 {
    var out: std.ArrayList([]u8) = .empty;
    errdefer {
        for (out.items) |it| allocator.free(it);
        out.deinit(allocator);
    }

    for (paths) |p| {
        const first = try resolveFirstVolume(allocator, p);
        var dup = false;
        for (out.items) |existing| {
            if (std.mem.eql(u8, existing, first)) {
                dup = true;
                break;
            }
        }
        if (dup) {
            allocator.free(first);
        } else {
            try out.append(allocator, first);
        }
    }
    return try out.toOwnedSlice(allocator);
}

/// Strips archive extensions to derive a clean folder name for smart extraction.
pub fn archiveStem(path: []const u8) []const u8 {
    var base = zutil.basename(path);
    // Strip .001 if split
    if (std.mem.lastIndexOfScalar(u8, base, '.')) |dot| {
        if (base[dot + 1 ..].len >= 3 and allDigits(base[dot + 1 ..])) {
            base = base[0..dot];
        }
    }
    // Double tar extensions
    const double_exts = [_][]const u8{
        ".tar.gz",    ".tar.xz",     ".tar.bz2",     ".tar.zst", ".tar.lzma", ".tar.z",
        ".part1.rar", ".part01.rar", ".part001.rar",
    };
    for (double_exts) |ext| {
        if (std.ascii.endsWithIgnoreCase(base, ext)) return base[0 .. base.len - ext.len];
    }
    // Single extension
    if (std.mem.lastIndexOfScalar(u8, base, '.')) |dot| {
        if (dot > 0) return base[0..dot];
    }
    return base;
}

test "volume stem and dedup" {
    try std.testing.expectEqualStrings("foo", archiveStem("/tmp/foo.tar.gz"));
    try std.testing.expectEqualStrings("bar", archiveStem("/tmp/bar.7z.001"));
    try std.testing.expectEqualStrings("baz", archiveStem("/tmp/baz.zip"));
    try std.testing.expectEqualStrings("qux", archiveStem("/tmp/qux.tgz"));
    try std.testing.expectEqualStrings("my.file", archiveStem("/tmp/my.file.7z"));
}
